import ClientProtocol
import CustomDump
import DaemonEvents
import Foundation
import SQLiteData
import Testing

@testable import DaemonSync

@Suite(.timeLimit(.minutes(1)))
final class SyncedCopyTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func holdsOnlySharedTablesAndPosition() async throws {
    let copy = try SyncedCopy(file: file)
    let tables = try await copy.database.read { db in
      try #sql(#"SELECT "name" FROM "sqlite_master" WHERE "type" = 'table' ORDER BY "name""#, as: String.self).fetchAll(db)
    }
    expectNoDifference(tables, ["grdb_migrations", "repos", "syncPosition", "workflowLabels", "workflows"])
    #expect(try await copy.position == nil)
  }

  @Test
  func appliesEventsAndCarriesOnAfterReopening() async throws {
    try await expectEnd { try await $0.receive([added(1), added(2)]) }
    let copy = try open()
    #expect(try await copy.position == position(2))
    try await expectEnd(of: copy) { try await $0.receive([added(3)], after: 2) }
    try await expectContents(of: copy, notes: [1, 2, 3], position: position(3))
  }

  @Test
  func ignoresEventsItHas() async throws {
    let copy = try open()
    try await expectEnd(of: copy) { try await $0.receive([added(1), added(2), added(2), added(1), added(3)]) }
    try await expectContents(of: copy, notes: [1, 2, 3], position: position(3))
  }

  @Test(arguments: [0, 2])
  func stopsAtMissingEvent(last: Int) async throws {
    let copy = try open()
    let events = (0..<last).map { added($0 + 1) } + [added(last + 2), added(last + 1)]
    await #expect(throws: SyncedCopyError.missingEvents(after: last, before: last + 2)) { try await copy.receive(events) }
    try await expectContents(of: copy, notes: Array(0..<last).map { $0 + 1 }, position: last == 0 ? nil : position(last))
  }

  @Test
  func stopsAtUnknownEvent() async throws {
    let copy = try open()
    let unknown = LoggedEvent(sequence: 2, name: "note.later", payload: "{}")
    await #expect(throws: SyncedCopyError.unknownEvent(sequence: 2, name: "note.later")) {
      try await copy.receive([added(1), unknown, added(3)])
    }
    try await expectContents(of: copy, notes: [1], position: position(1))
  }

  @Test(arguments: [#"{"id":"text"}"#, #"{"id":1}"#, #"{"id":2,"failsAfterChange":true}"#])
  func undoesEventItCannotApply(payload: String) async throws {
    let copy = try open()
    let bad = LoggedEvent(sequence: 2, name: NoteAdded.name, payload: payload)
    let error = await #expect(throws: SyncedCopyError.self) { try await copy.receive([added(1), bad, added(3)]) }
    guard case .notApplied(sequence: 2, name: NoteAdded.name, _) = error else {
      Issue.record("Unexpected error: \(String(describing: error))")
      return
    }
    try await expectContents(of: copy, notes: [1], position: position(1))
  }

  @Test(arguments: [LogPosition(logID: "other", sequence: 0), LogPosition(logID: "other", sequence: 1), LogPosition(logID: "log", sequence: 0)])
  func refusesEventsFromAnotherPosition(start: LogPosition) async throws {
    let copy = try open()
    try await expectEnd(of: copy) { try await $0.receive([added(1)]) }
    await #expect(throws: SyncedCopyError.differentLog) {
      try await copy.apply(stream([added(2)]), startingAt: start, to: position(1))
    }
    try await expectContents(of: copy, notes: [1], position: position(1))
  }

  @Test
  func newCopyRefusesToStartAfterBeginning() async throws {
    let copy = try open()
    await #expect(throws: SyncedCopyError.differentLog) {
      try await copy.apply(stream([]), startingAt: position(1), to: nil)
    }
  }

  @Test
  func refusesDifferentTablesAndLeavesThemAlone() async throws {
    try await expectEnd { try await $0.receive([added(1)]) }
    let changes: [(inout DatabaseMigrator) -> Void] = [
      { _ in },
      { $0.registerNotes(definition: #""id" INTEGER PRIMARY KEY, "text" TEXT"#) },
      {
        $0.registerNotes()
        $0.registerMigration("Newer") { try $0.execute(sql: "DROP TABLE notes") }
      },
    ]
    for registerTables in changes {
      #expect(throws: SyncedCopyError.differentTables(path: file.path(percentEncoded: false))) {
        try SyncedCopy(file: file, eventTypes: [NoteAdded.self], registerTables: registerTables)
      }
    }
    try await expectContents(of: open(), notes: [1], position: position(1))
  }

  @Test
  func refusesDatabaseThatIsNotACopy() throws {
    let other = try DatabaseQueue(path: file.path(percentEncoded: false))
    try other.write { try $0.execute(sql: "CREATE TABLE other (id INTEGER)") }
    #expect(throws: SyncedCopyError.differentTables(path: file.path(percentEncoded: false))) { try open() }
    #expect(try other.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master") } == ["other"])
  }

  @Test
  func finishesInterruptedCreation() async throws {
    _ = try SyncedCopy(file: file, eventTypes: []) { _ in }
    try await expectContents(of: open(), notes: [], position: nil)
  }

  @Test
  func refusesDuplicateEventNames() {
    #expect(throws: SyncedCopyError.duplicateName(NoteAdded.name)) {
      try SyncedCopy(file: file, eventTypes: [NoteAdded.self, NoteAdded.self]) { $0.registerNotes() }
    }
  }

  private var file: URL { folder.appending(path: "copy.sqlite") }

  private func open() throws -> SyncedCopy {
    try SyncedCopy(file: file, eventTypes: [NoteAdded.self]) { $0.registerNotes() }
  }

  /// Expects `body` to apply every event, and then end because its stream does.
  private func expectEnd(of copy: SyncedCopy? = nil, _ body: (SyncedCopy) async throws -> Void) async throws {
    let copy = try copy ?? open()
    await #expect(throws: CancellationError.self) { try await body(copy) }
  }

  private func expectContents(of copy: SyncedCopy, notes: [Int], position: LogPosition?) async throws {
    let savedNotes = try await copy.database.read { try Note.order(by: \.id).fetchAll($0) }
    let savedPosition = try await copy.position
    expectNoDifference(savedNotes.map(\.id), notes)
    expectNoDifference(savedPosition, position)
  }
}

private func position(_ sequence: Int) -> LogPosition {
  LogPosition(logID: "log", sequence: sequence)
}

/// The event with this number, which adds the note with the same ID.
private func added(_ sequence: Int) -> LoggedEvent {
  LoggedEvent(sequence: sequence, name: NoteAdded.name, payload: #"{"id":\#(sequence)}"#)
}

private func stream(_ events: [LoggedEvent]) -> AsyncThrowingStream<LoggedEvent, any Error> {
  AsyncThrowingStream { continuation in
    for event in events { continuation.yield(event) }
    continuation.finish()
  }
}

extension SyncedCopy {
  fileprivate func receive(_ events: [LoggedEvent], after sequence: Int? = nil) async throws {
    try await apply(
      stream(events),
      startingAt: LogPosition(logID: "log", sequence: sequence ?? 0),
      to: sequence.map { LogPosition(logID: "log", sequence: $0) }
    )
  }
}

@Table
private struct Note: Hashable, Sendable {
  let id: Int
}

private struct NoteAdded: DaemonEvent {
  static let name = "note.added"
  var id: Int
  var failsAfterChange: Bool?

  func apply(to db: Database) throws {
    try Note.insert { Note(id: id) }.execute(db)
    if failsAfterChange == true { throw CocoaError(.featureUnsupported) }
  }
}

extension DatabaseMigrator {
  fileprivate mutating func registerNotes(definition: String = #""id" INTEGER PRIMARY KEY"#) {
    registerMigration("Create 'notes' table") { try $0.execute(sql: "CREATE TABLE notes (\(definition)) STRICT") }
  }
}
