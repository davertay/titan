import CustomDump
import DaemonEvents
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import DaemonStore

@Suite(.dependency(\.date.now, now))
struct EventLogTests {
  private let notesDatabase = NotesDatabase()

  @Test
  func savesAndAppliesEventsInOrder() async throws {
    try await withLog { database, log in
      let text = try await log.write { transaction in
        try transaction.append(NoteAdded(id: 1, text: "first"))
        try transaction.append(NoteAdded(id: 2, text: "second"))
        try transaction.append(NoteRemoved(id: 1))
        return try Note.select(\.text).fetchOne(transaction.db)
      }
      #expect(text == "second")
      let contents = try Contents(database)
      let events = contents.events
      expectNoDifference(events.map(\.sequence), [1, 2, 3])
      expectNoDifference(events.map(\.name), ["note.added", "note.added", "note.removed"])
      expectNoDifference(events.map(\.createdAt), [now, now, now])
      #expect(try JSONDecoder().decode(NoteAdded.self, from: Data(events[1].payload.utf8)).text == "second")
      expectNoDifference(contents.notes, [Note(id: 2, text: "second")])
    }
  }

  @Test
  func errorAfterAppendingRollsBack() async throws {
    try await withLog { database, log in
      await #expect(throws: CancellationError.self) {
        try await log.write { transaction in
          try transaction.append(NoteAdded(id: 1, text: "lost"))
          throw CancellationError()
        }
      }
      try expectEmpty(database)
    }
  }

  @Test
  func caughtErrorFromApplyingRollsBack() async throws {
    try await withLog { database, log in
      await #expect(throws: DatabaseError.self) {
        try await log.write { transaction in
          try transaction.append(NoteAdded(id: 1, text: "first"))
          try? transaction.append(NoteAdded(id: 1, text: "same ID"))
        }
      }
      try expectEmpty(database)
    }
  }

  @Test
  func eventsSurviveReopening() async throws {
    let before = try await withLog { database, log in
      try await log.write { transaction in
        try transaction.append(NoteAdded(id: 1, text: "first"))
        try transaction.append(NoteAdded(id: 2, text: "second"))
      }
      return try Contents(database)
    }
    try await withLog { database, log in
      expectNoDifference(try Contents(database), before)
      try await log.write { try $0.append(NoteRemoved(id: 1)) }
      expectNoDifference(try Contents(database).events.map(\.sequence), [1, 2, 3])
    }
  }

  @Test
  func numbersOfDeletedEventsAreNotReused() async throws {
    try await withLog { database, log in
      try await log.write { transaction in
        try transaction.append(NoteAdded(id: 1, text: "first"))
        try transaction.append(NoteAdded(id: 2, text: "second"))
      }
      try await database.writer.write { try EventRecord.delete().execute($0) }
    }
    try await withLog { database, log in
      let contents = try Contents(database)
      #expect(contents.events.isEmpty)
      #expect(contents.notes.count == 2)
      try await log.write { try $0.append(NoteRemoved(id: 1)) }
      expectNoDifference(try Contents(database).events.map(\.sequence), [3])
    }
  }

  @Test
  func payloadOverLimitIsReportedAndRollsBack() async throws {
    let envelope = try JSONEncoder().encode(NoteAdded(id: 1, text: "")).count
    let largest = String(repeating: "a", count: 65_536 - envelope)
    try await withLog { database, log in
      let error = EventLogError.payloadTooLarge(name: "note.added", size: 65_537)
      await withKnownIssue {
        await #expect(throws: error) {
          try await log.write { transaction in
            try transaction.append(NoteAdded(id: 2, text: "lost"))
            try? transaction.append(NoteAdded(id: 1, text: largest + "a"))
          }
        }
      } matching: {
        $0.description.contains(error.localizedDescription)
      }
      try expectEmpty(database)

      try await log.write { try $0.append(NoteAdded(id: 1, text: largest)) }
      #expect(try Contents(database).events.map(\.payload.utf8.count) == [65_536])
    }
  }

  @Test
  func unlistedTypeIsReportedAndRollsBack() async throws {
    try await withLog { database, log in
      let error = EventLogError.unlistedType("DaemonStoreTests.UnlistedNoteAdded")
      await withKnownIssue {
        await #expect(throws: error) {
          try await log.write { transaction in
            try transaction.append(NoteAdded(id: 1, text: "lost"))
            try? transaction.append(UnlistedNoteAdded())
          }
        }
      } matching: {
        $0.description.contains(error.localizedDescription)
      }
      try expectEmpty(database)
    }
  }

  private func withLog<Result>(_ body: (DaemonDatabase, EventLog) async throws -> Result) async throws -> Result {
    let database = try notesDatabase.open()
    let result = try await body(database, EventLog(database: database, types: [NoteAdded.self, NoteRemoved.self]))
    try database.close()
    return result
  }
}
