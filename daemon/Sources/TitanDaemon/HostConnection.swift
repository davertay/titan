import Foundation
import HostProtocol
import HummingbirdWebSocket
import IssueReporting
import Logging
import NIOWebSocket

/// Carries messages between one host's WebSocket and the session its token belongs to.
struct HostConnection: Sendable {
  let session: HostSession
  let token: HostToken
  let maxMessageSize: Int
  /// Drops the connection if the host doesn't answer a close in time.
  let closeAfterTimeout: @Sendable () -> Void

  func serve(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    try await withLogger(session.logger) { _ in
      var messages = inbound.messages(maxSize: maxMessageSize).makeAsyncIterator()
      guard let first = try await messages.next() else { return }

      let (commands, continuation) = AsyncStream<DaemonMessage>.makeStream()
      do throws(HostRefusal) {
        guard case .register(let registration) = Self.decode(first) else { throw .notRegistered }
        try await session.register(registration, commands: continuation)
      } catch {
        Logger.current.warning("Refused a host's connection", metadata: ["reason": "\(error.reason)"])
        try await outbound.close(error.closeCode, reason: error.reason)
        return
      }

      await withTaskGroup { group in
        group.addTask { await send(commands, to: outbound) }
        await receive(&messages, outbound)
        group.cancelAll()
      }
    }
  }

  /// Closes the connection once the session ends.
  private func send(_ commands: AsyncStream<DaemonMessage>, to outbound: WebSocketOutboundWriter) async {
    // Sending fails only once the connection is ending, which also ends `receive`.
    for await command in commands {
      guard let data = try? JSONEncoder().encode(command) else {
        reportIssue("Couldn't encode a command for a host.")
        continue
      }
      try? await outbound.write(.text(String(decoding: data, as: UTF8.self)))
    }
    closeAfterTimeout()
    try? await outbound.close(.normalClosure, reason: nil)
  }

  /// Returns once no more messages can arrive, after telling the session why.
  private func receive(_ messages: inout WebSocketInboundMessageStream.AsyncIterator, _ outbound: WebSocketOutboundWriter) async {
    do {
      while let message = try await messages.next() {
        guard let message = Self.decode(message) else {
          let reason = "The host sent a malformed message."
          Logger.current.warning("Closing a host's connection", metadata: ["reason": "\(reason)"])
          try? await outbound.close(.dataInconsistentWithMessage, reason: reason)
          return await session.end(reason: reason)
        }
        if case .diagnostic(let diagnostic) = message {
          report(diagnostic)
        } else {
          await session.receive(message)
        }
      }
      await session.connectionLost(reason: "The host's connection closed.")
    } catch {
      await session.connectionLost(reason: "The host's connection failed: \(error)")
    }
  }

  /// Reports the host's diagnostic as the daemon's own. The library takes only locations in Swift source, so the text has the host's.
  private func report(_ diagnostic: HostMessage.Diagnostic) {
    let line = diagnostic.line.map { ":\($0)" } ?? ""
    let location = diagnostic.file.map { " at \($0)\(line)" } ?? ""
    let severity: IssueSeverity =
      switch diagnostic.severity {
      case .warning: .warning
      case .error, .unknown: .error
      }
    reportIssue(token.redacted(in: "Host diagnostic\(location): \(diagnostic.message)"), severity: severity)
  }

  private static func decode(_ message: WebSocketMessage) -> HostMessage? {
    guard case .text(let text) = message else { return nil }
    return try? JSONDecoder().decode(HostMessage.self, from: Data(text.utf8))
  }
}

/// Why a host's connection can't serve a session. The reason never quotes what the host sent, which could hold its token.
enum HostRefusal: Error, Hashable {
  case notRegistered
  case wrongSession
  case alreadyConnected
  case sessionEnded
  case unsupportedVersion(Int)

  /// At most 123 bytes, the limit for a WebSocket close.
  var reason: String {
    switch self {
    case .notRegistered: "The first message wasn't a valid registration."
    case .wrongSession: "The session ID doesn't match the token."
    case .alreadyConnected: "The session already has a host."
    case .sessionEnded: "The session has ended."
    case .unsupportedVersion(let version):
      "Host protocol version \(version) is unsupported. This daemon supports version \(HostProtocolConstants.protocolVersion)."
    }
  }

  var closeCode: WebSocketErrorCode {
    switch self {
    case .notRegistered: .dataInconsistentWithMessage
    case .wrongSession, .alreadyConnected, .sessionEnded: .policyViolation
    case .unsupportedVersion: WebSocketErrorCode(codeNumber: HostProtocolConstants.unsupportedVersionCloseCode)
    }
  }
}
