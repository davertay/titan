import Foundation

public enum SyncedCopyError: Error, Hashable, LocalizedError {
  case differentLog
  case differentTables(path: String)
  case duplicateName(String)
  case missingEvents(after: Int, before: Int)
  case notApplied(sequence: Int, name: String, reason: String)
  case unknownEvent(sequence: Int, name: String)

  public var errorDescription: String? {
    switch self {
    case .differentLog:
      "The Titan daemon's event log isn't the one this copy of its data follows."
    case .differentTables(let path):
      "The copy of the Titan daemon's data at \(path) doesn't have the tables this version of Titan uses."
    case .duplicateName(let name):
      "More than one event type is named \(name)."
    case .missingEvents(let last, let next):
      "The Titan daemon sent event \(next) straight after event \(last)."
    case .notApplied(let sequence, let name, let reason):
      "Can't apply event \(sequence), \(name), to the copy of the Titan daemon's data: \(reason)"
    case .unknownEvent(let sequence, let name):
      "This version of Titan doesn't know the type of event \(sequence), \(name)."
    }
  }
}
