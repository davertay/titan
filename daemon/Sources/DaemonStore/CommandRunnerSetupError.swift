import Foundation

public enum CommandRunnerSetupError: Error, Hashable, LocalizedError {
  case duplicateName(String)
  case reservedName(String)

  public var errorDescription: String? {
    switch self {
    case .duplicateName(let name):
      "More than one command handler is for a command named \(name)."
    case .reservedName(let name):
      "A command handler is for a command named \(name), which is a name the client protocol reserves."
    }
  }
}
