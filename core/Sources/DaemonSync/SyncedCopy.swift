import ClientProtocol
import DaemonClient
import DaemonEvents
import Foundation
import SQLiteData
import WorkflowDatabase

/// A client's own copy of the daemon's tables, in a file that follows one daemon's log.
///
/// The file holds nothing else, because the copy is disposable: the daemon has the real data.
public final class SyncedCopy: Sendable {
  private let writer: any DatabaseWriter
  private let eventTypes: [String: any DaemonEvent.Type]

  /// For querying and observing the copy. Only `sync(with:)` changes it.
  public var database: any DatabaseReader { writer }

  /// Opens the copy, and creates it if there is no file. The folder must exist.
  ///
  /// Throws `SyncedCopyError.differentTables`, and leaves the file's tables as they are, if they aren't the ones this version uses.
  public convenience init(file: URL) throws {
    try self.init(file: file, eventTypes: SharedEvents.types) { $0.registerSharedMigrations() }
  }

  init(file: URL, eventTypes: [any DaemonEvent.Type], registerTables: (inout DatabaseMigrator) -> Void) throws {
    var typesByName: [String: any DaemonEvent.Type] = [:]
    for type in eventTypes {
      guard typesByName.updateValue(type, forKey: type.name) == nil else { throw SyncedCopyError.duplicateName(type.name) }
    }
    self.eventTypes = typesByName

    var migrator = DatabaseMigrator()
    migrator.registerMigration(SavedPosition.migrationName, migrate: SavedPosition.createTable(_:))
    registerTables(&migrator)

    let path = file.path(percentEncoded: false)
    // SQLiteData's `defaultDatabase(path:)` ignores the path in tests.
    writer = try DatabasePool(path: path)
    if try writer.read(SavedPosition.canCreateTables(in:)) { try migrator.migrate(writer) }
    let isCurrent = try writer.read { try migrator.hasCompletedMigrations($0) && !migrator.hasSchemaChanges($0) }
    guard isCurrent else { throw SyncedCopyError.differentTables(path: path) }
  }

  /// Applies the events that the copy has missed, then each new one as it arrives. Runs until it is cancelled or throws.
  ///
  /// Each event is saved in one transaction with the position it moves the copy to, so the copy stays at the last event applied
  /// however this ends. Calling it again carries on from there.
  ///
  /// Throws a `DaemonClientError` if the connection ends, or a `SyncedCopyError` if the copy can't follow the daemon's log.
  public func sync(with client: DaemonClient) async throws {
    let position = try await position
    let subscription = try await client.subscribe(from: position)
    try await apply(subscription, startingAt: subscription.start, to: position)
  }

  /// Where the copy ends, or `nil` if it has no events yet.
  var position: LogPosition? {
    get async throws { try await writer.read { try SavedPosition.fetchOne($0)?.position } }
  }

  /// - Parameter position: Where the copy ended when the daemon was asked for the events.
  func apply(
    _ events: some AsyncSequence<LoggedEvent, any Error>,
    startingAt start: LogPosition,
    to position: LogPosition?
  ) async throws {
    guard start == position ?? LogPosition(logID: start.logID, sequence: 0) else { throw SyncedCopyError.differentLog }
    for try await event in events {
      try await apply(event, logID: start.logID)
    }
    // Cancellation ends a subscription without an error.
    throw CancellationError()
  }

  private func apply(_ event: LoggedEvent, logID: String) async throws {
    do {
      try await writer.write { [eventTypes] db in
        let position = try SavedPosition.fetchOne(db)?.position ?? LogPosition(logID: logID, sequence: 0)
        guard position.logID == logID else { throw SyncedCopyError.differentLog }
        guard event.sequence > position.sequence else { return }
        guard event.sequence == position.sequence + 1 else {
          throw SyncedCopyError.missingEvents(after: position.sequence, before: event.sequence)
        }
        guard let type = eventTypes[event.name] else {
          throw SyncedCopyError.unknownEvent(sequence: event.sequence, name: event.name)
        }
        try JSONDecoder().decode(type, from: Data(event.payload.utf8)).apply(to: db)
        try SavedPosition.save(LogPosition(logID: logID, sequence: event.sequence), in: db)
      }
    } catch let error as SyncedCopyError {
      throw error
    } catch {
      try Task.checkCancellation()
      throw SyncedCopyError.notApplied(sequence: event.sequence, name: event.name, reason: "\(error)")
    }
  }
}
