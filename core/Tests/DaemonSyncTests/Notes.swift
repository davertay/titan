import ClientProtocol
import DaemonEvents
import DaemonSync
import SQLiteData

@Table
struct Note: Hashable, Sendable {
  let id: Int
}

struct NoteAdded: DaemonEvent {
  static let name = "note.added"
  var id: Int
  var failsAfterChange: Bool?

  func apply(to db: Database) throws {
    try Note.insert { Note(id: id) }.execute(db)
    if failsAfterChange == true { throw NoteFailure(text: "private words") }
  }
}

struct NoteFailure: Error {
  var text: String
}

/// The event with this number, which adds the note with the same ID unless it is given another.
func added(_ sequence: Int, note: Int? = nil) -> LoggedEvent {
  LoggedEvent(sequence: sequence, name: NoteAdded.name, payload: #"{"id":\#(note ?? sequence)}"#)
}

extension DatabaseMigrator {
  mutating func registerNotes(definition: String? = nil) {
    registerMigration("Create 'notes' table") {
      try $0.execute(sql: "CREATE TABLE notes (\(definition ?? #""id" INTEGER PRIMARY KEY"#)) STRICT")
    }
  }
}

func notes(in client: SyncClient) async throws -> [Int] {
  try await client.database.read { try Note.order(by: \.id).fetchAll($0).map(\.id) }
}
