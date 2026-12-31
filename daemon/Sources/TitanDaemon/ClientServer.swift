import ClientProtocol
import Foundation
import Hummingbird
import HummingbirdCore
import HummingbirdWebSocket
import Logging
import NIOCore
import ServiceLifecycle

/// Serves the WebSocket that clients connect to, on the loopback address only.
struct ClientServer: Service {
  private static let host = "127.0.0.1"
  private static let maxMessageSize = 1 << 16

  let port: Int
  let authorizer: any ClientAuthorizing
  let handler: ClientRequestHandler
  let logger: Logger
  /// Called with the port once the server accepts connections.
  let onRunning: @Sendable (Int) async -> Void

  func run() async throws {
    let application = Application(
      router: httpRouter(),
      server: webSocketServer(),
      configuration: ApplicationConfiguration(address: .hostname(Self.host, port: port)),
      onServerRunning: { channel in await onRunning(channel.localAddress?.port ?? port) },
      logger: logger
    )
    do {
      try await application.run()
    } catch let error as IOError where error.errnoCode == EADDRINUSE {
      throw DaemonError.portInUse(port)
    }
  }

  private func webSocketServer() -> HTTPServerBuilder {
    HTTPServerBuilder { responder in
      PromptShutdownChannel(
        base: HTTP1WebSocketUpgradeChannel(
          responder: responder,
          configuration: .init(ws: .init(closeTimeout: .seconds(3), validateUTF8: true)),
          shouldUpgrade: { request, channel, _ in
            if let status = refusal(for: request) {
              try await RefusedUpgradeHandler.install(on: channel, status: status)
              return .dontUpgrade
            }
            return .upgrade([:]) { inbound, outbound, _ in
              try await serve(inbound, outbound)
            }
          }
        )
      )
    }
  }

  private func serve(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    for try await message in inbound.messages(maxSize: Self.maxMessageSize) {
      let reply =
        switch message {
        case .text(let text): handler.reply(to: text)
        case .binary: ClientReply.error(.init(id: nil, code: .invalid, message: "Send messages as text frames."))
        }
      let data = try JSONEncoder().encode(reply)
      try await outbound.write(.text(String(decoding: data, as: UTF8.self)))
    }
  }

  /// Answers requests that don't ask for a WebSocket.
  private func httpRouter() -> Router<BasicRequestContext> {
    let router = Router()
    router.get(RouterPath(ConnectionSettings.clientPath)) { request, _ in
      Response(status: refusal(for: request.head) ?? .upgradeRequired)
    }
    return router
  }

  private func refusal(for request: HTTPRequest) -> HTTPResponse.Status? {
    guard request.path?.prefix(while: { $0 != "?" }) == ConnectionSettings.clientPath[...] else { return .notFound }
    guard let token = Self.bearerToken(in: request), authorizer.isAuthorized(token) else { return .unauthorized }
    return nil
  }

  private static func bearerToken(in request: HTTPRequest) -> String? {
    guard let parts = request.headerFields[.authorization]?.split(separator: " ", maxSplits: 1), parts.count == 2 else { return nil }
    return parts[0].lowercased() == "bearer" ? String(parts[1]) : nil
  }
}
