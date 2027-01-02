import Foundation
import HostProtocol
import SQLiteData

@testable import DaemonStore

/// A place for a daemon's database. The folder is deleted when the test drops this.
final class TemporaryDatabase: Sendable {
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  var file: DatabaseFile { DatabaseFile(url: folder.appending(path: "daemon.sqlite")) }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  /// What the database holds once no daemon is using it.
  func savedRecords() throws -> SavedRecords {
    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    return try database.writer.read { db in
      let hostEventRecords = try HostEventRecord.order(by: \.seq).fetchAll(db)
      return SavedRecords(
        sessions: try HostSessionRecord.all.fetchAll(db),
        commands: try HostCommandRecord.all.fetchAll(db),
        hostEventRecords: hostEventRecords,
        hostEvents: try hostEventRecords.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) },
        sharedEvents: try EventRecord.all.fetchAll(db)
      )
    }
  }
}

struct SavedRecords: Sendable {
  let sessions: [HostSessionRecord]
  let commands: [HostCommandRecord]
  let hostEventRecords: [HostEventRecord]
  /// The decoded content of `hostEventRecords`, in the same order.
  let hostEvents: [HostEvent]
  let sharedEvents: [EventRecord]
}

/// The events of a turn that answers with these pieces of text.
func turnEvents(_ texts: [String]) -> [HostEvent] {
  texts.map { .textDelta(.init(text: $0)) } + [.turnEnd(.init(reason: .completed))]
}
