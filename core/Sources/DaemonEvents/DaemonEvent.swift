import SQLiteData

/// A change to the daemon's state. Its JSON encoding is the payload saved in the event log.
public protocol DaemonEvent: Codable, Sendable {
  /// Identifies the type in saved events, such as `turn.ended`. Never change one that has shipped.
  static var name: String { get }

  /// Changes the tables that hold the state. Runs in the transaction that appends the event.
  ///
  /// Must not read the event log, because old events get deleted.
  func apply(to db: Database) throws
}
