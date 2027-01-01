import Foundation

public enum EventLogError: Error, Hashable, LocalizedError {
  case duplicateName(String)
  case payloadTooLarge(name: String, size: Int)
  case unlistedType(String)
  case unreadable(reason: String)

  public var errorDescription: String? {
    switch self {
    case .duplicateName(let name):
      "More than one event type is named \(name)."
    case .payloadTooLarge(let name, let size):
      "The payload of a \(name) event is \(size) bytes. The limit is \(EventLog.maxPayloadSize)."
    case .unlistedType(let type):
      "The event type \(type) isn't in the daemon's list of event types."
    case .unreadable(let reason):
      "Can't read the event log: \(reason)"
    }
  }
}
