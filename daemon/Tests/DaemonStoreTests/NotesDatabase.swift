import CustomDump
import Foundation
import SQLiteData

@testable import DaemonStore

let now = Date(timeIntervalSince1970: 1_234_567_890)

/// A database file in a temporary folder, which is deleted with this object.
final class NotesDatabase: Sendable {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  func open() throws -> DaemonDatabase {
    try DaemonDatabase(file: DatabaseFile(url: folder.appending(path: "daemon.sqlite")), migrator: .notes)
  }
}

struct Contents: Equatable {
  var events: [EventRecord] = []
  var notes: [Note] = []
  var commands: [CommandRecord] = []
}

extension Contents {
  init(_ database: DaemonDatabase) throws {
    self = try database.writer.read { db in
      Contents(
        events: try EventRecord.order(by: \.sequence).fetchAll(db),
        notes: try Note.order(by: \.id).fetchAll(db),
        commands: try CommandRecord.order(by: \.commandID).fetchAll(db)
      )
    }
  }
}

func expectEmpty(_ database: DaemonDatabase) throws {
  expectNoDifference(try Contents(database), Contents())
}
