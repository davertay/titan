import Foundation
import HostProtocol
import SQLiteData

/// Saves the events that hosts send, text deltas included.
public struct HostEventStore: Sendable {
  private let writer: any DatabaseWriter

  public init(database: DaemonDatabase) {
    writer = database.writer
  }

  /// Saves all of the events in one commit, or none if this throws. Cancelling the calling task doesn't stop it.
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
    // In the calling task, cancellation could interrupt the transaction.
    try await Task {
      try await writer.write { db in
        for record in records { try HostEventRecord.insert { record }.execute(db) }
      }
    }
    .value
  }
}
