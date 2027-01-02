import Foundation
import HostProtocol
import SQLiteData

/// Saves live sessions, the events that their hosts send, text deltas included, and the commands that the hosts haven't finished.
/// The async methods return once their changes are committed. Cancelling the calling task doesn't stop them.
public struct HostMessageStore: Sendable {
  private let writer: any DatabaseWriter

  public init(database: DaemonDatabase) {
    writer = database.writer
  }

  /// Saves the session until it is removed, which lets a restarted daemon restore it.
  public func saveSession(id: String, tokenHash: HostTokenHash) async throws {
    try await write { db in
      // The host's first events can be saved before its session is.
      let lastEvent = try HostEventRecord.where { $0.sessionID.eq(id) }.order { $0.seq.desc() }.fetchOne(db)
      try HostSessionRecord.insert {
        HostSessionRecord(sessionID: id, tokenHash: tokenHash.rawValue, lastSeq: lastEvent?.seq ?? 0)
      }
      .execute(db)
    }
  }

  /// Removes an ended session and its unfinished commands, if they were saved, but keeps its events.
  public func removeSession(id: String) async throws {
    try await write { db in
      try HostSessionRecord.find(id).delete().execute(db)
      try HostCommandRecord.where { $0.sessionID.eq(id) }.delete().execute(db)
    }
  }

  /// The sessions that the last daemon left running. Call this only before starting any, because it also removes the commands
  /// of sessions that were never saved.
  public func loadSessions() throws -> [SavedHostSession] {
    try writer.write { db in
      try HostCommandRecord.where { !$0.sessionID.in(HostSessionRecord.select(\.sessionID)) }.delete().execute(db)
      return try HostSessionRecord.order(by: \.sessionID).fetchAll(db)
        .map { session in
          let commands = try HostCommandRecord.where { $0.sessionID.eq(session.sessionID) }.order(by: \.position).fetchAll(db)
          return SavedHostSession(
            id: session.sessionID,
            tokenHash: HostTokenHash(saved: session.tokenHash),
            unfinishedCommands: try commands.map {
              .init(id: $0.commandID, command: try JSONDecoder().decode(HostCommand.self, from: Data($0.content.utf8)))
            },
            lastSeq: session.lastSeq
          )
        }
    }
  }

  /// Saves the command until its final event is saved.
  public func save(_ command: DaemonMessage.Command, sessionID: String) async throws {
    let content = String(decoding: try JSONEncoder().encode(command.command), as: UTF8.self)
    try await write { db in
      try HostCommandRecord.insert {
        HostCommandRecord.Draft(sessionID: sessionID, commandID: command.id, content: content)
      }
      .execute(db)
    }
  }

  /// Saves all of the events and removes the commands they finish in one commit, or changes nothing if this throws. The events
  /// must be in order.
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
    guard let lastSeq = events.last?.seq else { return }
    let finishedCommandIDs = events.filter(\.event.isFinal).map(\.commandId)
    try await write { db in
      for record in records { try HostEventRecord.insert { record }.execute(db) }
      try HostSessionRecord.find(sessionID).update { $0.lastSeq = lastSeq }.execute(db)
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
