import Foundation

public enum CommandRunnerError: Error, Hashable, LocalizedError {
  case reusedID(String, savedCommand: String)
  case unknownCommand(String)
  case unlistedType(String)
  case unreadableCommand(String)
  case unreadableResult(String, command: String)

  public var errorDescription: String? {
    switch self {
    case .reusedID(let id, let savedCommand):
      "The command ID \"\(id)\" was already used for another command, \"\(savedCommand)\". Send this command with a new ID."
    case .unknownCommand(let name):
      "This daemon doesn't know the command \"\(name)\"."
    case .unlistedType(let type):
      "No handler for the command type \(type) is in the daemon's list of command handlers."
    case .unreadableCommand(let name):
      "The content of the command \"\(name)\" isn't valid."
    case .unreadableResult(let id, let command):
      "The command \"\(command)\" with the ID \"\(id)\" already ran, but this daemon can't read its saved result."
    }
  }
}
