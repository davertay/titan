import Foundation

protocol AgentSessionLaunching: Sendable {
  /// Returns a running session, or throws if the launch fails.
  func start() async throws -> any AgentSession
}

protocol AgentSession: Sendable {
  var id: String { get }

  /// Starts a turn and streams its events. The stream finishes when the turn completes, and throws if it fails.
  /// The turn carries on if the stream is dropped. Throws `AgentSessionError.busy` during a turn, and `.ended` after the end.
  func send(_ prompt: String) async throws -> AsyncThrowingStream<AgentEvent, any Error>

  /// Fails the running turn, if there is one. Returns at the same time as `waitUntilEnded()`.
  func end() async

  /// Returns once the session has ended, whether through `end()` or by itself, and nothing it started is left running.
  func waitUntilEnded() async
}

enum AgentEvent: Hashable, Sendable {
  case text(String)
}

enum AgentSessionError: Error, Hashable, LocalizedError {
  case startFailed(reason: String)
  case busy
  case turnFailed(reason: String)
  case ended(reason: String)

  var errorDescription: String? {
    switch self {
    case .startFailed(let reason): "The session couldn't start (see the daemon's log): \(reason)"
    case .busy: "The session is still working on an earlier prompt."
    case .turnFailed(let reason): "The turn failed: \(reason)"
    case .ended(let reason): "The session ended: \(reason)"
    }
  }
}
