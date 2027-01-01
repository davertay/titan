import ClientProtocol
import DaemonClient
import DaemonEvents
import Dependencies
import Foundation
import SQLiteData
import WorkflowDatabase
import os

/// A client's own copy of the daemon's tables, in a file that follows one daemon's log.
///
/// The file holds nothing else, because the copy is disposable: the daemon has the real data.
final class SyncedCopy: Sendable {
  private let writer: any DatabaseWriter
  private let eventTypes: [String: any DaemonEvent.Type]
  private let onRebuild: @Sendable (RebuildReason) -> Void

  /// For querying and observing the copy. Only syncing changes it.
  var database: any DatabaseReader { writer }

  /// Wipes the copy if its tables aren't the ones this version uses, because replaying the log is the only way to fill them.
  convenience init(file: URL) throws {
    try self.init(file: file, eventTypes: SharedEvents.types) { $0.registerSharedMigrations() }
  }

  /// - Parameter onRebuild: Called after each wipe.
  init(
    file: URL,
    eventTypes: [any DaemonEvent.Type],
    onRebuild: @escaping @Sendable (RebuildReason) -> Void = { $0.log() },
    registerTables: (inout DatabaseMigrator) -> Void
  ) throws {
    var typesByName: [String: any DaemonEvent.Type] = [:]
    for type in eventTypes {
      guard typesByName.updateValue(type, forKey: type.name) == nil else { throw SyncedCopyError.duplicateName(type.name) }
    }
    self.eventTypes = typesByName
    self.onRebuild = onRebuild

    var migrator = DatabaseMigrator()
    migrator.registerMigration(SavedPosition.migrationName, migrate: SavedPosition.createTable(_:))
    registerTables(&migrator)

    let path = file.path(percentEncoded: false)
    // SQLiteData's `defaultDatabase(path:)` ignores the path in tests.
    writer = try DatabasePool(path: path)
    switch try writer.read({ try CopyContents(of: $0, migrator: migrator) }) {
    case .currentTables:
      break
    case .nothing:
      try migrator.migrate(writer)
    case .differentTables:
      try writer.erase()
      onRebuild(.differentTables)
      try migrator.migrate(writer)
    case .notACopy:
      throw SyncedCopyError.notACopy(path: path)
    }
  }

  /// Follows the daemon's log until it is cancelled or throws. An `UnappliedEvent` has already been reported when it is thrown.
  /// Calls `onFollowing` once the daemon has accepted the subscription and the copy is ready for its events, then `onCopied` after
  /// each one is saved. Both get the number of the copy's last event.
  func sync(with client: DaemonClient, onFollowing: (Int) -> Void = { _ in }, onCopied: (Int) -> Void = { _ in }) async throws {
    let position = try await position
    let subscription = try await client.subscribe(from: position)
    try await follow(subscription, startingAt: subscription.start, copyEndingAt: position, onFollowing: onFollowing, onCopied: onCopied)
  }

  /// Where the copy ends, or `nil` if it has no events yet.
  var position: LogPosition? {
    get async throws { try await writer.read { try SavedPosition.fetchOne($0)?.position } }
  }

  func follow(
    _ events: some AsyncSequence<LoggedEvent, any Error>,
    startingAt start: LogPosition,
    copyEndingAt position: LogPosition?,
    onFollowing: (Int) -> Void = { _ in },
    onCopied: (Int) -> Void = { _ in }
  ) async throws {
    if start != position {
      guard start.sequence == 0 else { throw SyncedCopyError.missingEvents(after: 0, before: start.sequence + 1) }
      if let position { try await rebuild(copyEndingAt: position, startingAt: start) }
    }
    onFollowing(start.sequence)
    for try await event in events {
      onCopied(try await apply(event, logID: start.logID))
    }
    // Cancellation ends a subscription without an error.
    throw CancellationError()
  }

  /// Empties the tables instead of recreating them, so that database observers keep working.
  private func rebuild(copyEndingAt position: LogPosition, startingAt start: LogPosition) async throws {
    try await writer.write { db in
      guard try SavedPosition.fetchOne(db)?.position == position else { throw SyncedCopyError.changedByAnotherSync }
      try CopyContents.deleteRows(in: db)
      try SavedPosition.save(start, in: db)
    }
    onRebuild(
      start.logID == position.logID
        ? .pastEndOfLog(position)
        : .differentLog(copy: position.logID, daemon: start.logID)
    )
  }

  /// Returns the number of the copy's last event, which is a later one if the copy already had this event.
  private func apply(_ event: LoggedEvent, logID: String) async throws -> Int {
    do {
      return try await writer.write { [eventTypes] db in
        let position = try SavedPosition.fetchOne(db)?.position ?? LogPosition(logID: logID, sequence: 0)
        guard position.logID == logID else { throw SyncedCopyError.changedByAnotherSync }
        guard event.sequence > position.sequence else { return position.sequence }
        guard event.sequence == position.sequence + 1 else {
          throw SyncedCopyError.missingEvents(after: position.sequence, before: event.sequence)
        }
        guard let type = eventTypes[event.name] else {
          throw UnappliedEvent(sequence: event.sequence, name: event.name, problem: .unknownType)
        }
        try JSONDecoder().decode(type, from: Data(event.payload.utf8)).apply(to: db)
        try SavedPosition.save(LogPosition(logID: logID, sequence: event.sequence), in: db)
        return event.sequence
      }
    } catch let error as SyncedCopyError {
      throw error
    } catch let unapplied as UnappliedEvent {
      Logger.daemonSync.error("Stopped syncing: \(unapplied.localizedDescription, privacy: .public)")
      throw unapplied
    } catch {
      try Task.checkCancellation()
      let unapplied = UnappliedEvent(sequence: event.sequence, name: event.name, problem: .failed)
      reportIssue("Stopped syncing: \(unapplied.localizedDescription) \(UnappliedEvent.summary(of: error))")
      throw unapplied
    }
  }
}
