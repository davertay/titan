import Foundation
import HostProtocol
import SQLiteData

/// Saves the events that hosts send, text deltas included, and the commands that they haven't finished.
public struct HostMessageStore: Sendable {
  private let writer: any DatabaseWriter

  public init(database: DaemonDatabase) {
    writer = database.writer
  }

  /// Saves the command until its final event is saved. Cancelling the calling task doesn't stop it.
  public func save(_ command: DaemonMessage.Command, sessionID: String) async throws {
    let content = String(decoding: try JSONEncoder().encode(command.command), as: UTF8.self)
    try await write { db in
      try HostCommandRecord.insert {
        HostCommandRecord.Draft(sessionID: sessionID, commandID: command.id, content: content)
      }
      .execute(db)
    }
  }

  /// Saves all of the events and removes the commands they finish in one commit, or changes nothing if this throws.
  /// Cancelling the calling task doesn't stop it.
  public func save(_ events: [HostMessage.Event], sessionID: String) async throws {
    let encoder = JSONEncoder()
    let records = try events.map { event in
      HostEventRecord(
        sessionID: sessionID,
        seq: event.seq,
        commandID: event.commandId,
        content: String(decoding: try encoder.encode(event.event), as: UTF8.self)
      )
    }
    let finishedCommandIDs = events.filter(\.event.isFinal).map(\.commandId)
    try await write { db in
      for record in records { try HostEventRecord.insert { record }.execute(db) }
      try HostCommandRecord
        .where { $0.sessionID.eq(sessionID) && $0.commandID.in(finishedCommandIDs) }
        .delete()
        .execute(db)
    }
  }

  /// In the calling task, cancellation could interrupt the transaction.
  private func write(_ updates: @escaping @Sendable (Database) throws -> Void) async throws {
    try await Task { try await writer.write(updates) }.value
  }
}
