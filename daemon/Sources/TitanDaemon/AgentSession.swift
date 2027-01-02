import Foundation

protocol AgentSessionLaunching: Sendable {
  /// Returns a running session, or throws if the launch fails.
  /// - Parameter onCreate: Gets the session before anything is launched for it, so that it can be ended during the launch.
  ///   If this throws, nothing is launched.
  func start(onCreate: @Sendable (any AgentSession) async throws -> Void) async throws -> any AgentSession
}

protocol AgentSession: Sendable {
  var id: String { get }

  /// Starts a turn and streams its events. The stream finishes when the turn completes, and throws if it fails.
  /// The turn carries on if the stream is dropped. Throws `AgentSessionError.busy` during a turn, and `.ended` after the end.
  func send(_ prompt: String) async throws -> AsyncThrowingStream<AgentEvent, any Error>

  /// Fails the start or running turn at once, and stops what the session started in the background.
  /// Does nothing if the session has already ended.
  func end(reason: String) async

  /// Saves the session for the next daemon. A running turn carries on, but its stream throws `AgentSessionError.daemonRestarting`.
  /// - Parameter reason: Why the session ends instead, if it is still starting. No client has its ID yet.
  func leave(reason: String) async

  /// Returns once the session has ended, whether through `end(reason:)` or by itself, and nothing it started is left running.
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
  /// The turn carries on without its client.
  case daemonRestarting

  var errorDescription: String? {
    switch self {
    case .startFailed(let reason): "The session couldn't start (see the daemon's log): \(reason)"
    case .busy: "The session is still working on an earlier prompt."
    case .turnFailed(let reason): "The turn failed: \(reason)"
    case .ended(let reason): "The session ended: \(reason)"
    case .daemonRestarting: "The daemon is restarting. The turn carries on, but the rest of its reply won't arrive here."
    }
  }
}
