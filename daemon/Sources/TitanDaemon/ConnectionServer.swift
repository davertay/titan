import ClientProtocol
import Foundation
import Hummingbird
import HummingbirdCore
import HummingbirdWebSocket
import Logging
import NIOCore
import ServiceLifecycle

struct ConnectionServer: Service {
  private static let hostPath = "/host"
  private static let maxMessageSize = 1 << 16
  private static let closeTimeoutSeconds: Int64 = 3

  let port: Int
  let clientAuthorizer: any ClientAuthorizing
  let hostTokens: any HostTokenStoring
  let connections: any ConnectionCounting
  let clientHandler: ClientRequestHandler
  let logger: Logger
  let onRunning: @Sendable (Int) async -> Void

  func run() async throws {
    let application = Application(
      router: httpRouter(),
      server: webSocketServer(),
      configuration: ApplicationConfiguration(address: .hostname(ConnectionSettings.address, port: port)),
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
          configuration: .init(ws: .init(closeTimeout: .seconds(Self.closeTimeoutSeconds), validateUTF8: true)),
          shouldUpgrade: { request, channel, _ in try await upgradeDecision(for: request, on: channel) }
        )
      )
    }
  }

  private func upgradeDecision(
    for request: HTTPRequest,
    on channel: any Channel
  ) async throws -> ShouldUpgradeResult<WebSocketDataHandler<HTTP1WebSocketUpgradeChannel.Context>> {
    switch access(for: request) {
    case .refused(let status):
      try await RefusedUpgradeHandler.install(on: channel, status: status)
      return .dontUpgrade
    case .allowed(let peer):
      return .upgrade([:]) { inbound, outbound, _ in
        try await withGracefulShutdownHandler {
          try await serve(peer, inbound, outbound)
        } onGracefulShutdown: {
          closeAfterTimeout(channel)
        }
      }
    }
  }

  /// Hummingbird's own timeout doesn't start until `serve` returns, which a peer that never answers the close prevents.
  private func closeAfterTimeout(_ channel: any Channel) {
    channel.eventLoop.scheduleTask(in: .seconds(Self.closeTimeoutSeconds)) { channel.close(promise: nil) }
  }

  private func serve(_ peer: Peer, _ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    connections.opened(peer)
    defer { connections.closed(peer) }
    switch peer {
    case .client: try await serveClient(inbound, outbound)
    case .host: try await serveHost(inbound)
    }
  }

  /// Handles requests side by side, so that a long turn doesn't hold up the others.
  private func serveClient(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    let send: ClientRequestHandler.Send = { reply in
      let data = try JSONEncoder().encode(reply)
      try await outbound.write(.text(String(decoding: data, as: UTF8.self)))
    }
    try await withThrowingDiscardingTaskGroup { group in
      for try await message in inbound.messages(maxSize: Self.maxMessageSize) {
        group.addTask {
          // Sending fails only once the connection is ending, which also ends the loop.
          switch message {
          case .text(let text): try? await clientHandler.handle(text, send: send)
          case .binary: try? await send(.error(.init(id: nil, code: .invalid, message: "Send messages as text frames.")))
          }
        }
      }
      group.cancelAll()
    }
  }

  /// Keeps the connection open and discards what the host sends.
  private func serveHost(_ inbound: WebSocketInboundStream) async throws {
    for try await _ in inbound {}
  }

  /// Answers requests that don't ask for a WebSocket.
  private func httpRouter() -> Router<BasicRequestContext> {
    let router = Router()
    for path in [ConnectionSettings.clientPath, Self.hostPath] {
      router.get(RouterPath(path)) { request, _ in
        switch access(for: request.head) {
        case .allowed: Response(status: .upgradeRequired)
        case .refused(let status): Response(status: status)
        }
      }
    }
    return router
  }

  private enum Access {
    case allowed(Peer)
    case refused(HTTPResponse.Status)
  }

  private func access(for request: HTTPRequest) -> Access {
    guard let peer = Self.peer(for: request) else { return .refused(.notFound) }
    guard let token = Self.bearerToken(in: request), isAuthorized(token, as: peer) else { return .refused(.unauthorized) }
    return .allowed(peer)
  }

  private static func peer(for request: HTTPRequest) -> Peer? {
    guard let path = request.path?.prefix(while: { $0 != "?" }) else { return nil }
    switch String(path) {
    case ConnectionSettings.clientPath: return .client
    case hostPath: return .host
    default: return nil
    }
  }

  private func isAuthorized(_ token: String, as peer: Peer) -> Bool {
    switch peer {
    case .client: clientAuthorizer.isAuthorized(token)
    case .host: hostTokens.isAuthorized(token)
    }
  }

  private static func bearerToken(in request: HTTPRequest) -> String? {
    guard let parts = request.headerFields[.authorization]?.split(separator: " ", maxSplits: 1), parts.count == 2 else { return nil }
    return parts[0].lowercased() == "bearer" ? String(parts[1]) : nil
  }
}
