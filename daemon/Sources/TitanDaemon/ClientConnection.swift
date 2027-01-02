import ClientProtocol
import DaemonStore
import Foundation
import HummingbirdWebSocket
import Logging

/// Serves the requests that arrive on one client's WebSocket.
struct ClientConnection: Sendable {
  let handler: ClientRequestHandler
  let requests: UnansweredRequests
  let eventLog: EventLog
  let maxMessageSize: Int
  let logger: Logger

  /// Handles requests side by side, so that a long turn or a subscription doesn't hold up the others.
  func serve(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    let send = Self.sender(to: outbound)
    try await withThrowingDiscardingTaskGroup { group in
      func answer(_ finalMessage: @escaping @Sendable () async throws -> ClientReply) {
        // Sending fails only once the connection is ending, which also ends the loop.
        group.addTask { await requests.answer { try? await send(finalMessage()) } }
      }

      var subscriptions = ClientSubscriptions(eventLog: eventLog, logger: logger, send: send)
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
        case .subscribe(let subscribe):
          if !subscriptions.start(subscribe, in: &group) {
            answer { .error(.init(id: subscribe.id, code: .invalid, message: "This connection already has a subscription with this ID.")) }
          }
        case .unsubscribe(let unsubscribe):
          subscriptions.cancel(id: unsubscribe.id)
        case .unknown(let type, let id):
          answer { .error(.init(id: id, code: .unsupported, message: "This daemon doesn't know the message type \"\(type)\".")) }
        }
      }
      group.cancelAll()
    }
  }

  private static func sender(to outbound: WebSocketOutboundWriter) -> ClientRequestHandler.Send {
    { reply in
      let data = try JSONEncoder().encode(reply)
      try await outbound.write(.text(String(decoding: data, as: UTF8.self)))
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
