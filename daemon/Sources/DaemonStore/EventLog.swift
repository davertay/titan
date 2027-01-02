import ClientProtocol
import DaemonEvents
import SQLiteData

/// Saves events and applies them to the daemon's tables.
public struct EventLog: Sendable {
  static let maxPayloadSize = 1 << 16
  /// How many events a follower holds in memory at once.
  static let pageSize = 50

  private let writer: any DatabaseWriter
  private let growth: LogGrowth
  private let listedTypes: Set<ObjectIdentifier>

  /// - Parameter types: Every type of event that can be appended. Throws if two have the same name.
  public init(database: DaemonDatabase, types: [any DaemonEvent.Type]) throws(EventLogError) {
    var names: Set<String> = []
    for type in types {
      guard names.insert(type.name).inserted else { throw .duplicateName(type.name) }
    }
    writer = database.writer
    growth = database.logGrowth
    listedTypes = Set(types.map { ObjectIdentifier($0) })
  }

  /// Runs `body` in one transaction. Everything it does rolls back if it throws, or if any event can't be appended.
  /// Returns after the commit and the work registered with `afterCommit`. Cancelling the calling task stops neither.
  public func write<Result: Sendable>(_ body: @escaping @Sendable (EventTransaction) throws -> Result) async throws -> Result {
    // In the calling task, cancellation could interrupt the transaction or reach the work.
    try await Task {
      let (result, hasGrown, work) = try await writer.write { db in
        let transaction = EventTransaction(db: db, listedTypes: listedTypes)
        let result = try body(transaction)
        if let failure = transaction.failure { throw failure }
        return (result, transaction.lastEvent != nil, transaction.workAfterCommit)
      }
      if hasGrown { growth.signal() }
      for start in work { start() }
      return result
    }
    .value
  }

  /// Passes on every event after a position, once and in order, then each new one after it commits. Runs until it is cancelled or throws.
  ///
  /// Reads no further ahead than one page while `onEvent` runs, and never holds up a write.
  /// Throws `EventLogError.unreadable` if it can't read the log, or whatever the closures throw.
  ///
  /// - Parameters:
  ///   - position: Where the follower's copy ends, if it has one.
  ///   - onStart: Called first, with `position` if this log has it, or else with the beginning of this log.
  public func follow(
    from position: LogPosition?,
    onStart: (LogPosition) async throws -> Void,
    onEvent: (LoggedEvent) async throws -> Void
  ) async throws {
    // Listening before the first read means that no commit goes unnoticed.
    let signals = growth.signals()
    let start = try await read { try Self.start(for: position, in: $0) }
    try await onStart(start)

    var last = start.sequence
    func catchUp() async throws {
      while true {
        let page = try await read { [last] in try Self.page(after: last, in: $0) }
        for event in page {
          try await onEvent(event)
          last = event.sequence
        }
        if page.count < Self.pageSize { return }
      }
    }
    try await catchUp()
    for await _ in signals { try await catchUp() }
    try Task.checkCancellation()
  }

  private func read<Value: Sendable>(_ body: @escaping @Sendable (Database) throws -> Value) async throws -> Value {
    do {
      return try await writer.read(body)
    } catch let error as EventLogError {
      throw error
    } catch {
      try Task.checkCancellation()
      throw EventLogError.unreadable(reason: "\(error)")
    }
  }

  private static func start(for position: LogPosition?, in db: Database) throws -> LogPosition {
    guard let logID = try LogIdentity.select(\.id).fetchOne(db) else { throw EventLogError.unreadable(reason: "The log has no ID.") }
    let lastEvent = try EventRecord.order { $0.sequence.desc() }.select(\.sequence).limit(1).fetchOne(db) ?? 0
    if let position, position.logID == logID, (0...lastEvent).contains(position.sequence) { return position }
    return LogPosition(logID: logID, sequence: 0)
  }

  private static func page(after sequence: Int, in db: Database) throws -> [LoggedEvent] {
    try EventRecord.where { $0.sequence > sequence }.order(by: \.sequence).limit(pageSize).fetchAll(db)
      .map { LoggedEvent(sequence: $0.sequence, name: $0.name, payload: $0.payload) }
  }
}
