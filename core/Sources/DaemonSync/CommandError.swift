import Foundation

/// Why a command has no answer. The daemon's own refusals are `DaemonClientError.refused`.
public enum CommandError: Error, Hashable, LocalizedError {
  /// The command didn't reach a connection, so it hasn't run and won't.
  case neverSent
  /// The command was sent at least once, so it may have run, or may still.
  case outcomeUnknown

  public var errorDescription: String? {
    switch self {
    case .neverSent: "Titan isn't connected to its daemon, so nothing was done."
    case .outcomeUnknown: "The Titan daemon didn't answer, so this may or may not have been done."
    }
  }
}
