import DaemonEvents
import Foundation
import SQLiteData

@testable import DaemonStore

@Table
struct Note: Hashable, Sendable {
  let id: Int
  var text: String
}

struct NoteAdded: DaemonEvent {
  static let name = "note.added"
  var id: Int
  var text: String

  func apply(to db: Database) throws {
    try Note.insert { Note(id: id, text: text) }.execute(db)
  }
}

struct NoteRemoved: DaemonEvent {
  static let name = "note.removed"
  var id: Int

  func apply(to db: Database) throws {
    try Note.find(id).delete().execute(db)
  }
}

/// Has the name of a listed type, but is never listed itself.
struct UnlistedNoteAdded: DaemonEvent {
  static let name = NoteAdded.name

  func apply(to db: Database) throws {}
}

extension DatabaseMigrator {
  static var notes: Self {
    var migrator = DatabaseMigrator.daemon
    migrator.registerMigration("Create 'notes' table") { db in
      try #sql(#"CREATE TABLE "notes" ("id" INTEGER PRIMARY KEY, "text" TEXT NOT NULL) STRICT"#).execute(db)
    }
    return migrator
  }
}
