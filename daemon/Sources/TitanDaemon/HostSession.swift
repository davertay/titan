import HostProtocol
import Logging

/// A session run by the host that registers for it. It ends for good when that host exits or loses its connection.
/// Both usually happen, in either order, and only the first counts.
actor HostSession: AgentSession {
  static let startLimit = Duration.seconds(15)
  /// How long a start waits, after losing the connection, for the exit code of a host that is on its way out.
  static let exitCodeLimit = Duration.seconds(1)

  private enum State {
    case waitingForHost
    case starting(commandID: String)
    case idle
    case runningTurn(commandID: String, AsyncThrowingStream<AgentEvent, any Error>.Continuation)
    case ended(reason: String)
  }

  private enum Connection {
    case awaited
    case open(commands: AsyncStream<DaemonMessage>.Continuation)
    /// The host's side ended it.
    case lost
    /// The session's end closed it.
    case closed
  }

  nonisolated let id: String
  private let clock: any Clock<Duration>
  /// Carries the session ID.
  nonisolated let logger: Logger
  private let onEnd: @Sendable () -> Void
  private let starting = AsyncThrowingStream<Never, any Error>.makeStream()
  private var state = State.waitingForHost
  private var connection = Connection.awaited
  private var commandCount = 0
  private var endWaiters: [CheckedContinuation<Void, Never>] = []
  private var startLimits: [Task<Void, any Error>] = []
  private var launching: Task<Void, any Error>?
  private var host: (any RunningHost)?
  private var stopping: Task<Void, Never>?

  /// - Parameter onEnd: Called once, before anyone waiting on the session learns that it ended.
  init(id: String, clock: any Clock<Duration>, logger: Logger, onEnd: @escaping @Sendable () -> Void) {
    self.id = id
    self.clock = clock
    var logger = logger
    logger[metadataKey: "session"] = "\(id)"
    self.logger = logger
    self.onEnd = onEnd
  }

  /// Launches the host and waits until the session is ready for prompts. Throws if it ends before that. Call this only once.
  /// Launches nothing if the session has already ended.
  func start(launch: @escaping @Sendable () async throws -> any RunningHost) async throws {
    if !hasEnded {
      limitStart(to: Self.startLimit) { state in
        let problem = if case .waitingForHost = state { "didn't connect" } else { "connected, but didn't start the session" }
        return "The host \(problem) within \(Self.startLimit.components.seconds) seconds."
      }
      let launching = Task { watch(try await launch()) }
      self.launching = launching
      try await launching.value
    }
    for try await _ in starting.stream {}
    try Task.checkCancellation()
  }

  func send(_ prompt: String) throws -> AsyncThrowingStream<AgentEvent, any Error> {
    switch state {
    case .idle: break
    case .waitingForHost, .starting, .runningTurn: throw AgentSessionError.busy
    case .ended(let reason): throw AgentSessionError.ended(reason: reason)
    }
    let (events, continuation) = AsyncThrowingStream<AgentEvent, any Error>.makeStream()
    state = .runningTurn(commandID: issue(.sendPrompt(.init(text: prompt))), continuation)
    return events
  }

  func waitUntilEnded() async {
    if !hasEnded { await withCheckedContinuation { endWaiters.append($0) } }
    // A launch in progress sets `stopping` only when it finishes.
    _ = await launching?.result
    await stopping?.value
  }

  // MARK: - Host side

  /// Makes the caller's connection the session's only one. `commands` finishes when the session ends.
  /// A refusal leaves a session that already has a host as it is.
  func register(_ registration: HostMessage.Register, commands: AsyncStream<DaemonMessage>.Continuation) throws(HostRefusal) {
    guard registration.protocolVersion == HostProtocolConstants.protocolVersion else {
      let refusal = HostRefusal.unsupportedVersion(registration.protocolVersion)
      if case .waitingForHost = state { end(reason: refusal.reason) }
      throw refusal
    }
    guard registration.sessionId == id else { throw .wrongSession }
    if hasEnded { throw .sessionEnded }
    guard case .awaited = connection else { throw .alreadyConnected }
    connection = .open(commands: commands)
    state = .starting(commandID: issue(.startSession))
  }

  /// Ignores anything that doesn't belong to the command in progress.
  func receive(_ message: HostMessage) {
    guard case .event(let event) = message else {
      return logIgnoredMessage()
    }
    switch (state, event.event) {
    case (.starting(event.commandId), .sessionStarted):
      state = .idle
      cancelStartLimits()
      starting.continuation.finish()
    case (.starting(event.commandId), .error(let error)):
      end(reason: error.message)
    case (.runningTurn(event.commandId, let turn), .textDelta(let delta)):
      turn.yield(.text(delta.text))
    case (.runningTurn(event.commandId, let turn), .turnEnd):
      state = .idle
      turn.finish()
    case (.runningTurn(event.commandId, let turn), .error(let error)):
      state = .idle
      turn.finish(throwing: AgentSessionError.turnFailed(reason: error.message))
    default:
      logIgnoredMessage()
    }
  }

  /// Must not be called for a connection that `register` refused.
  func connectionLost(reason: String) {
    guard case .open = connection else { return }
    connection = .lost
    if case .starting = state {
      limitStart(to: Self.exitCodeLimit) { _ in reason }
    } else {
      end(reason: reason)
    }
  }

  func end(reason: String) {
    if hasEnded { return }
    let previous = state
    state = .ended(reason: reason)
    cancelStartLimits()
    stopHost()
    onEnd()
    logger.info("Session ended", metadata: ["reason": "\(reason)"])
    closeConnection()
    starting.continuation.finish(throwing: AgentSessionError.startFailed(reason: reason))
    if case .runningTurn(_, let turn) = previous {
      turn.finish(throwing: AgentSessionError.ended(reason: reason))
    }
    endWaiters.forEach { $0.resume() }
    endWaiters = []
  }

  private var hasEnded: Bool {
    if case .ended = state { true } else { false }
  }

  private var hasLostConnection: Bool {
    if case .lost = connection { true } else { false }
  }

  private func closeConnection() {
    guard case .open(let commands) = connection else { return }
    connection = .closed
    commands.finish()
  }

  private func watch(_ host: any RunningHost) {
    self.host = host
    // The session can end while its host is still being launched.
    if hasEnded { return stopHost() }
    Task {
      let exit = await host.waitUntilExit()
      // A dying host can lose its connection first, which already ends the session.
      let isUnexpected = !hasEnded || hasLostConnection
      logger.log(level: isUnexpected ? .warning : .info, "Host exited", metadata: ["reason": "\(exit.reason)"])
      end(reason: exit.reason)
    }
  }

  private func stopHost() {
    guard let host else { return }
    stopping = Task { await host.stop() }
  }

  private func limitStart(to limit: Duration, reason: @escaping @Sendable (State) -> String) {
    startLimits.append(clock.after(limit) { await self.failStart(reason: reason) })
  }

  private func failStart(reason: (State) -> String) {
    switch state {
    case .waitingForHost, .starting: end(reason: reason(state))
    case .idle, .runningTurn, .ended: break
    }
  }

  private func cancelStartLimits() {
    startLimits.forEach { $0.cancel() }
    startLimits = []
  }

  func issue(_ command: HostCommand) -> String {
    commandCount += 1
    let commandID = "c\(commandCount)"
    if case .open(let commands) = connection {
      commands.yield(.command(.init(id: commandID, command: command)))
    }
    return commandID
  }

  private func logIgnoredMessage() {
    logger.debug("Ignored an unknown or unexpected message from a host")
  }
}
