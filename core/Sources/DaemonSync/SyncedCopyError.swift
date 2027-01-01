import Foundation

public enum SyncedCopyError: Error, Hashable, LocalizedError {
  case changedByAnotherSync
  case duplicateName(String)
  case missingEvents(after: Int, before: Int)
  case notACopy(path: String)
  case notApplied(sequence: Int, name: String, reason: String)
  case unknownEvent(sequence: Int, name: String)

  public var errorDescription: String? {
    switch self {
    case .changedByAnotherSync:
      "The copy of the Titan daemon's data was changed by another sync at the same time."
    case .duplicateName(let name):
      "More than one event type is named \(name)."
    case .missingEvents(let last, let next):
      "The Titan daemon sent event \(next) straight after event \(last)."
    case .notACopy(let path):
      "The database at \(path) isn't a copy of the Titan daemon's data."
    case .notApplied(let sequence, let name, let reason):
      "Can't apply event \(sequence), \(name), to the copy of the Titan daemon's data: \(reason)"
    case .unknownEvent(let sequence, let name):
      "This version of Titan doesn't know the type of event \(sequence), \(name)."
    }
  }
}
