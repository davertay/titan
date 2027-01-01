import Foundation

public enum CommandRunnerError: Error, Hashable, LocalizedError {
  case duplicateName(String)
  case unlistedType(String)

  public var errorDescription: String? {
    switch self {
    case .duplicateName(let name):
      "More than one command handler is for a command named \(name)."
    case .unlistedType(let type):
      "No handler for the command type \(type) is in the daemon's list of command handlers."
    }
  }
}
