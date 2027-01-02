import Synchronization

@testable import TitanDaemon

/// Starts sessions named "session-1", "session-2" and so on, unless it is given a failure.
final class FakeSessionLauncher: AgentSessionLaunching {
  private let failure: (any Error)?
  private let count = Mutex(0)
  private let started = AsyncStream<FakeSession>.makeStream()

  init(failure: (any Error)? = nil) {
    self.failure = failure
  }

  func start(onCreate: @Sendable (any AgentSession) async throws -> Void) async throws -> any AgentSession {
    if let failure { throw failure }
    let number = count.withLock { count in
      count += 1
      return count
    }
    let session = FakeSession(id: "session-\(number)")
    try await onCreate(session)
    started.continuation.yield(session)
    return session
  }

  /// Waits for the next session to start.
  func nextSession() async throws -> FakeSession {
    for await session in started.stream { return session }
    throw CancellationError()
  }
}

extension AgentSessionLaunching {
  func start() async throws -> any AgentSession {
    try await start { _ in }
  }
}

/// The test plays the agent: it waits for a prompt, then replies and ends the turn.
final class FakeSession: AgentSession {
  private enum State {
    case idle
    case running(AsyncThrowingStream<AgentEvent, any Error>.Continuation)
    case ended(reason: String)
  }

  let id: String
  private let state = Mutex(State.idle)
  private let prompts = AsyncStream<String>.makeStream()
  private let ending = AsyncStream<Never>.makeStream()

  init(id: String) {
    self.id = id
  }

  func send(_ prompt: String) async throws -> AsyncThrowingStream<AgentEvent, any Error> {
    let (events, continuation) = AsyncThrowingStream<AgentEvent, any Error>.makeStream()
    try state.withLock { state in
      switch state {
      case .idle: state = .running(continuation)
      case .running: throw AgentSessionError.busy
      case .ended(let reason): throw AgentSessionError.ended(reason: reason)
      }
    }
    prompts.continuation.yield(prompt)
    return events
  }

  func end(reason: String) async {
    die(reason: reason)
  }

  func leave(reason: String) async {
    endTurn(state: .idle, error: .daemonRestarting)
  }

  func waitUntilEnded() async {
    for await _ in ending.stream {}
  }

  /// Waits for the next turn to start.
  func nextPrompt() async throws -> String {
    for await prompt in prompts.stream { return prompt }
    throw CancellationError()
  }

  func reply(_ text: String) {
    state.withLock { state in
      if case .running(let turn) = state { turn.yield(.text(text)) }
    }
  }

  func completeTurn() {
    endTurn(state: .idle, error: nil)
  }

  func failTurn(reason: String) {
    endTurn(state: .idle, error: .turnFailed(reason: reason))
  }

  func die(reason: String) {
    endTurn(state: .ended(reason: reason), error: .ended(reason: reason))
    ending.continuation.finish()
  }

  private func endTurn(state newState: State, error: AgentSessionError?) {
    let turn = state.withLock { state -> AsyncThrowingStream<AgentEvent, any Error>.Continuation? in
      defer { state = newState }
      if case .running(let turn) = state { return turn }
      return nil
    }
    turn?.finish(throwing: error)
  }
}
