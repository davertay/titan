import Foundation
import HostProtocol
import HummingbirdWebSocket
import IssueReporting
import Logging
import NIOWebSocket

/// Carries messages between one host's WebSocket and the session its token belongs to.
struct HostConnection: Sendable {
  static let heartbeatInterval = Duration.seconds(HostProtocolConstants.heartbeatIntervalSeconds)
  /// How long a host can go without sending anything, which is two missed heartbeats.
  static let silenceLimit = heartbeatInterval * 2

  let session: HostSession
  let token: HostToken
  /// Drops the connection if the host doesn't answer a close in time.
  let closeAfterTimeout: @Sendable () -> Void
  /// Drops the connection at once.
  let drop: @Sendable () -> Void

  func serve(_ inbound: WebSocketInboundStream, _ outbound: WebSocketOutboundWriter) async throws {
    try await withLogger(session.logger) { _ in
      try await serve(inbound, outbound, clock: session.clock)
    }
  }

  private func serve(
    _ inbound: WebSocketInboundStream,
    _ outbound: WebSocketOutboundWriter,
    clock: some Clock<Duration>
  ) async throws {
    let silence = SilenceTimer(clock: clock)
    try await withThrowingTaskGroup { group in
      defer { group.cancelAll() }
      group.addTask {
        try await silence.wait(for: Self.silenceLimit)
        Logger.current.warning("Dropping a silent host's connection", metadata: ["limit": "\(Self.silenceLimit)"])
        // A dead host would never answer a close.
        drop()
      }

      var messages = inbound.messages(maxSize: HostProtocolConstants.maxHostMessageBytes).makeAsyncIterator()
      guard let first = try await messages.next() else { return }
      silence.restart()

      let (outgoing, continuation) = AsyncStream<DaemonMessage>.makeStream()
      let connectionID: Int
      do throws(HostRefusal) {
        guard case .register(let registration) = Self.decode(first) else { throw .notRegistered }
        connectionID = try await session.register(registration, messages: continuation)
      } catch {
        Logger.current.warning("Refused a host's connection", metadata: ["reason": "\(error.reason)"])
        try await outbound.close(error.closeCode, reason: error.reason)
        return
      }

      let registered = clock.now
      group.addTask { await send(outgoing, to: outbound) }
      group.addTask { try await sendHeartbeats(to: continuation, clock: clock, since: registered) }
      await receive(&messages, outbound, connectionID: connectionID) { silence.restart() }
    }
  }

  /// Runs until it is cancelled.
  private func sendHeartbeats<HeartbeatClock: Clock<Duration>>(
    to messages: AsyncStream<DaemonMessage>.Continuation,
    clock: HeartbeatClock,
    since start: HeartbeatClock.Instant
  ) async throws {
    var next = start
    while true {
      next = next.advanced(by: Self.heartbeatInterval)
      try await clock.sleep(until: next, tolerance: nil)
      messages.yield(.heartbeat)
    }
  }

  /// Closes the connection once the session ends or is left to the next daemon, or another connection replaces this one.
  /// A normal close tells the host to exit.
  private func send(_ messages: AsyncStream<DaemonMessage>, to outbound: WebSocketOutboundWriter) async {
    // Sending fails only once the connection is ending, which also ends `receive`.
    for await message in messages {
      guard let data = try? JSONEncoder().encode(message) else {
        reportIssue("Couldn't encode a message for a host.")
        continue
      }
      try? await outbound.write(.text(String(decoding: data, as: UTF8.self)))
    }
    closeAfterTimeout()
    let hasEnded = await session.hasEnded
    try? await outbound.close(hasEnded ? .normalClosure : .goingAway, reason: nil)
  }

  /// Returns once no more messages can arrive, after telling the session why.
  private func receive(
    _ messages: inout WebSocketInboundMessageStream.AsyncIterator,
    _ outbound: WebSocketOutboundWriter,
    connectionID: Int,
    onMessage: () -> Void
  ) async {
    do {
      while let message = try await messages.next() {
        onMessage()
        guard await session.isCurrent(connectionID) else { continue }
        guard let message = Self.decode(message) else {
          let reason = "The host sent a malformed message."
          Logger.current.warning("Closing a host's connection", metadata: ["reason": "\(reason)"])
          try? await outbound.close(.dataInconsistentWithMessage, reason: reason)
          return await session.end(reason: reason, from: connectionID)
        }
        switch message {
        case .heartbeat: break
        case .diagnostic(let diagnostic): report(diagnostic)
        case .register, .event, .unknown: await session.receive(message, from: connectionID)
        }
      }
      await session.connectionLost(connectionID, reason: "The host's connection closed.")
    } catch {
      await session.connectionLost(connectionID, reason: "The host's connection failed: \(error)")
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
  case sessionEnded
  case daemonRestarting
  case unsupportedVersion(Int)

  /// At most 123 bytes, the limit for a WebSocket close.
  var reason: String {
    switch self {
    case .notRegistered: "The first message wasn't a valid registration."
    case .wrongSession: "The session ID doesn't match the token."
    case .sessionEnded: "The session has ended."
    case .daemonRestarting: "The daemon is restarting."
    case .unsupportedVersion(let version):
      "Host protocol version \(version) is unsupported. This daemon supports version \(HostProtocolConstants.protocolVersion)."
    }
  }

  var closeCode: WebSocketErrorCode {
    switch self {
    case .notRegistered: .dataInconsistentWithMessage
    case .wrongSession: .policyViolation
    case .sessionEnded: .normalClosure
    case .daemonRestarting: .goingAway
    case .unsupportedVersion: WebSocketErrorCode(codeNumber: HostProtocolConstants.unsupportedVersionCloseCode)
    }
  }
}
