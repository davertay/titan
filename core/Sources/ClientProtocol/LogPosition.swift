/// A place in one daemon's event log.
public struct LogPosition: Codable, Hashable, Sendable {
  /// Identifies one history of events. A recreated database, or a different daemon, has a different ID.
  public var logID: String
  /// The number of the last event before this position, or 0 at the beginning of the log.
  public var sequence: Int

  public init(logID: String, sequence: Int) {
    self.logID = logID
    self.sequence = sequence
  }

  private enum CodingKeys: String, CodingKey {
    case logID = "logId"
    case sequence
  }
}

/// An event as the daemon saved it.
public struct LoggedEvent: Codable, Hashable, Sendable {
  public var sequence: Int
  /// The name of the event's type.
  public var name: String
  /// The event as JSON.
  public var payload: String

  public init(sequence: Int, name: String, payload: String) {
    self.sequence = sequence
    self.name = name
    self.payload = payload
  }
}
