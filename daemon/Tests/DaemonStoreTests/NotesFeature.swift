import ClientProtocol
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

struct AddNote: DaemonCommand {
  static let name = "note.add"
  var text: String

  struct Result: Codable, Hashable {
    var id: Int
  }
}

struct AddNoteHandler: CommandHandler {
  static let refusal = CommandRefusal(code: ErrorCode(rawValue: "emptyNote"), message: "The note is empty.")

  var onHandle: @Sendable (EventTransaction) throws -> Void = { _ in }
  var onCommit: @Sendable (Int) -> Void = { _ in }

  /// Refuses an empty note only after adding it, so that there is something to undo.
  func handle(_ command: AddNote, in transaction: EventTransaction) throws -> AddNote.Result {
    let id = try Note.all.fetchCount(transaction.db) + 1
    try transaction.append(NoteAdded(id: id, text: command.text))
    transaction.afterCommit { onCommit(id) }
    try onHandle(transaction)
    guard !command.text.isEmpty else { throw Self.refusal }
    return AddNote.Result(id: id)
  }
}

/// Has the name of a command with a handler, but has none itself.
struct UnlistedAddNote: DaemonCommand {
  static let name = AddNote.name
  typealias Result = AddNote.Result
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
