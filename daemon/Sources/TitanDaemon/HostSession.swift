import HostProtocol
import Logging

/// A session run by the host that registers for it. It ends for good when that host's connection does.
actor HostSession: AgentSession {
  private enum State {
    case waitingForHost
    case starting(commandID: String)
    case idle
    case runningTurn(commandID: String, AsyncThrowingStream<AgentEvent, any Error>.Continuation)
    case ended(reason: String)
  }

  nonisolated let id: String
  private let logger: Logger
  private let onEnd: @Sendable () -> Void
  private let starting = AsyncThrowingStream<Never, any Error>.makeStream()
  private var state = State.waitingForHost
  private var commands: AsyncStream<DaemonMessage>.Continuation?
  private var commandCount = 0
  private var endWaiters: [CheckedContinuation<Void, Never>] = []

  /// - Parameter onEnd: Called once, before anyone waiting on the session learns that it ended.
  init(id: String, logger: Logger, onEnd: @escaping @Sendable () -> Void) {
    self.id = id
    self.logger = logger
    self.onEnd = onEnd
  }

  /// Throws if the session ends before it is ready for prompts. Only one task may wait.
  func waitUntilStarted() async throws {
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

  func end() {
    end(reason: "The daemon ended it.")
  }

  func waitUntilEnded() async {
    if case .ended = state { return }
    await withCheckedContinuation { endWaiters.append($0) }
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
    switch state {
    case .waitingForHost: break
    case .starting, .idle, .runningTurn: throw .alreadyConnected
    case .ended: throw .sessionEnded
    }
    self.commands = commands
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

  /// Does nothing if the session has already ended.
  func end(reason: String) {
    let previous = state
    if case .ended = previous { return }
    state = .ended(reason: reason)
    onEnd()
    logger.info("Session ended", metadata: ["session": "\(id)", "reason": "\(reason)"])
    commands?.finish()
    starting.continuation.finish(throwing: AgentSessionError.startFailed(reason: reason))
    if case .runningTurn(_, let turn) = previous {
      turn.finish(throwing: AgentSessionError.ended(reason: reason))
    }
    endWaiters.forEach { $0.resume() }
    endWaiters = []
  }

  private func issue(_ command: HostCommand) -> String {
    commandCount += 1
    let commandID = "c\(commandCount)"
    commands?.yield(.command(.init(id: commandID, command: command)))
    return commandID
  }

  private func logIgnoredMessage() {
    logger.debug("Ignored an unknown or unexpected message from a host", metadata: ["session": "\(id)"])
  }
}
