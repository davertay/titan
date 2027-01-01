import ClientProtocol
import DaemonStore
import Foundation
import HummingbirdWebSocket
import Logging
import ServiceLifecycle

/// Serves the requests that arrive on one client's WebSocket.
struct ClientConnection: Sendable {
  typealias Send = ClientRequestHandler.Send

  let handler: ClientRequestHandler
  let requests: UnansweredRequests
  let eventLog: EventLog
  let maxMessageSize: Int
  let logger: Logger

  /// Handles requests side by side, so that a long turn or a subscription doesn't hold up the others.
  func serve(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    let send: Send = { reply in
      let data = try JSONEncoder().encode(reply)
      try await outbound.write(.text(String(decoding: data, as: UTF8.self)))
    }
    try await withThrowingDiscardingTaskGroup { group in
      func answer(_ finalMessage: @escaping @Sendable () async throws -> ClientReply) {
        // Sending fails only once the connection is ending, which also ends the loop.
        group.addTask { await requests.answer { try? await send(finalMessage()) } }
      }

      var subscriptions: [String: Task<Void, Never>] = [:]
      for try await message in inbound.messages(maxSize: maxMessageSize) {
        let request: ClientRequest
        do throws(InvalidMessage) {
          request = try Self.decode(message)
        } catch {
          answer { .error(.init(id: error.id, code: .invalid, message: error.reason)) }
          continue
        }

        switch request {
        case .query(let query):
          answer { handler.reply(to: query) }
        case .command(let command):
          answer { try await handler.reply(to: command, send: send) }
        case .subscribe(let request):
          guard subscriptions[request.id] == nil else {
            answer { .error(.init(id: request.id, code: .invalid, message: "This connection already has a subscription with this ID.")) }
            continue
          }
          let subscription = Task { await follow(request, send: send) }
          subscriptions[request.id] = subscription
          group.addTask {
            await withTaskCancellationOrGracefulShutdownHandler {
              await subscription.value
            } onCancelOrGracefulShutdown: {
              subscription.cancel()
            }
          }
        case .unsubscribe(let request):
          subscriptions.removeValue(forKey: request.id)?.cancel()
        case .unknown(let type, let id):
          answer { .error(.init(id: id, code: .unsupported, message: "This daemon doesn't know the message type \"\(type)\".")) }
        }
      }
      group.cancelAll()
    }
  }

  private func follow(_ request: ClientRequest.Subscribe, send: Send) async {
    do {
      try await eventLog.follow(from: request.position) { start in
        try await send(.subscribed(.init(id: request.id, start: start)))
      } onEvent: { event in
        try await send(.event(.init(id: request.id, event: event)))
      }
    } catch let error as EventLogError {
      logger.error("A subscription failed", metadata: ["reason": "\(error.localizedDescription)"])
      let message = "The daemon can't read its event log. The daemon's own log has the reason."
      try? await send(.error(.init(id: request.id, code: .subscriptionFailed, message: message)))
    } catch {
      // The subscription was cancelled, or sending failed because the connection is ending.
    }
  }

  private struct InvalidMessage: Error {
    var id: String?
    var reason: String
  }

  private static func decode(_ message: WebSocketMessage) throws(InvalidMessage) -> ClientRequest {
    guard case .text(let text) = message else { throw InvalidMessage(reason: "Send messages as text frames.") }
    let data = Data(text.utf8)
    do {
      return try JSONDecoder().decode(ClientRequest.self, from: data)
    } catch {
      let id = try? JSONDecoder().decode(Envelope.self, from: data).id
      throw InvalidMessage(id: id, reason: "The message isn't a valid request.")
    }
  }

  private struct Envelope: Decodable {
    var id: String
  }
}
