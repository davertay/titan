import DaemonEvents
import Dependencies
import Foundation
import IssueReporting
import SQLiteData

/// An open transaction that can append events. Use it only within the closure that receives it.
public final class EventTransaction {
  public let db: Database
  private let listedTypes: Set<ObjectIdentifier>
  /// The sequence number of the last event appended and not undone.
  private(set) var lastEvent: Int?
  private(set) var failure: (any Error)?
  private(set) var workAfterCommit: [@Sendable () -> Void] = []

  init(db: Database, listedTypes: Set<ObjectIdentifier>) {
    self.db = db
    self.listedTypes = listedTypes
  }

  /// Saves an event and applies it to the tables. If this throws, the transaction rolls back even if the error is caught.
  public func append<Event: DaemonEvent>(_ event: Event) throws {
    do {
      guard listedTypes.contains(ObjectIdentifier(Event.self)) else {
        throw EventLogError.unlistedType(String(reflecting: Event.self))
      }
      let payload = try JSONEncoder().encode(event)
      guard payload.count <= EventLog.maxPayloadSize else {
        throw EventLogError.payloadTooLarge(name: Event.name, size: payload.count)
      }
      @Dependency(\.date.now)
      var now
      try EventRecord.insert {
        EventRecord.Draft(name: Event.name, payload: String(decoding: payload, as: UTF8.self), createdAt: now)
      }
      .execute(db)
      lastEvent = Int(db.lastInsertedRowID)
      try event.apply(to: db)
    } catch {
      if let error = error as? EventLogError { reportIssue(error.localizedDescription) }
      failure = failure ?? error
      throw error
    }
  }

  /// Registers work to start once the transaction commits. It never runs if the transaction rolls back or the command is refused.
  ///
  /// The caller waits for `work`, so it must only start anything slow. It can be lost if the daemon crashes after the commit.
  /// A feature that needs certainty also saves the work as pending in its own table, and checks for it at startup.
  public func afterCommit(_ work: @escaping @Sendable () -> Void) {
    workAfterCommit.append(work)
  }

  /// If `body` throws, undoes its changes and forgets its events and work, but leaves the transaction open.
  func undoingOnError<Result>(_ body: () throws -> Result) throws -> Result {
    let earlierEvent = lastEvent
    let earlierWork = workAfterCommit
    var result: Result?
    do {
      try db.inSavepoint {
        result = try body()
        return .commit
      }
    } catch {
      lastEvent = earlierEvent
      workAfterCommit = earlierWork
      throw error
    }
    return result!
  }
}
