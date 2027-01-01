import DaemonEvents
import SQLiteData

/// Saves events and applies them to the daemon's tables.
public struct EventLog: Sendable {
  static let maxPayloadSize = 1 << 16

  private let writer: any DatabaseWriter
  private let listedTypes: Set<ObjectIdentifier>

  /// - Parameter types: Every type of event that can be appended. Throws if two have the same name.
  public init(database: DaemonDatabase, types: [any DaemonEvent.Type]) throws(EventLogError) {
    var names: Set<String> = []
    for type in types {
      guard names.insert(type.name).inserted else { throw .duplicateName(type.name) }
    }
    writer = database.writer
    listedTypes = Set(types.map { ObjectIdentifier($0) })
  }

  /// Runs `body` in one transaction. Everything it does rolls back if it throws, or if any event can't be appended.
  /// Returns after the commit and the work registered with `afterCommit`. Cancelling the calling task stops neither.
  public func write<Result: Sendable>(_ body: @escaping @Sendable (EventTransaction) throws -> Result) async throws -> Result {
    // In the calling task, cancellation could interrupt the transaction or reach the work.
    try await Task {
      let (result, work) = try await writer.write { db in
        let transaction = EventTransaction(db: db, listedTypes: listedTypes)
        let result = try body(transaction)
        if let failure = transaction.failure { throw failure }
        return (result, transaction.workAfterCommit)
      }
      for start in work { start() }
      return result
    }
    .value
  }
}
