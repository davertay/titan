import Foundation

public enum CommandRunnerError: Error, Hashable, LocalizedError {
  case duplicateName(String)
  case reservedName(String)
  case unknownCommand(String)
  case unlistedType(String)
  case unreadableCommand(String)

  public var errorDescription: String? {
    switch self {
    case .duplicateName(let name):
      "More than one command handler is for a command named \(name)."
    case .reservedName(let name):
      "A command handler is for a command named \(name), which is a name the client protocol reserves."
    case .unknownCommand(let name):
      "This daemon doesn't know the command \"\(name)\"."
    case .unlistedType(let type):
      "No handler for the command type \(type) is in the daemon's list of command handlers."
    case .unreadableCommand(let name):
      "The content of the command \"\(name)\" isn't valid."
    }
  }
}
