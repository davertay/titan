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
  private let rebuilds = LockIsolated<[RebuildReason]>([])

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
    await #expect(throws: UnappliedEvent(sequence: 2, name: "note.later", problem: .unknownType)) {
      try await copy.receive([added(1), unknown, added(3)])
    }
    try await expectContents(of: copy, notes: [1], position: position(1))
  }

  @Test(arguments: [
    (#"{"id":"private words"}"#, "Wrong type at /id."),
    (#"{"id":1}"#, "SQLite error 1555: UNIQUE constraint failed: notes.id"),
    (#"{"id":2,"failsAfterChange":true}"#, "NoteFailure"),
  ])
  func undoesAndReportsEventItCannotApply(payload: String, reason: String) async throws {
    let copy = try open()
    let bad = LoggedEvent(sequence: 2, name: NoteAdded.name, payload: payload)
    await withKnownIssue {
      await #expect(throws: UnappliedEvent(sequence: 2, name: NoteAdded.name, problem: .failed)) {
        try await copy.receive([added(1), bad, added(3)])
      }
    } matching: {
      $0.description.contains("event 2, note.added") && $0.description.contains(reason) && !$0.description.contains("private words")
    }
    try await expectContents(of: copy, notes: [1], position: position(1))
  }

  @Test(arguments: [
    (LogPosition(logID: "other", sequence: 0), RebuildReason.differentLog(copy: "log", daemon: "other")),
    (LogPosition(logID: "log", sequence: 0), .pastEndOfLog(position(3))),
  ])
  func rebuildsWhenDaemonStartsElsewhere(start: LogPosition, reason: RebuildReason) async throws {
    let copy = try open()
    try await expectEnd(of: copy) { try await $0.receive([added(1), added(2), added(3)]) }
    try await expectEnd(of: copy) {
      try await $0.apply(stream([added(1, note: 7), added(2, note: 8)]), startingAt: start, to: position(3))
    }
    try await expectContents(of: copy, notes: [7, 8], position: LogPosition(logID: start.logID, sequence: 2))
    expectNoDifference(rebuilds.value, [reason])
  }

  @Test
  func rebuildStoppedBeforeFirstEventCarriesOn() async throws {
    let start = LogPosition(logID: "other", sequence: 0)
    try await expectEnd { try await $0.receive([added(1), added(2)]) }
    try await expectEnd { try await $0.apply(stream([]), startingAt: start, to: position(2)) }
    try await expectContents(of: open(), notes: [], position: start)
    try await expectEnd { try await $0.apply(stream([added(1)]), startingAt: start, to: start) }
    try await expectContents(of: open(), notes: [1], position: LogPosition(logID: "other", sequence: 1))
    #expect(rebuilds.value.count == 1)
  }

  @Test
  func rebuildThatFailsPartwayLeavesCopyUnchanged() async throws {
    let copy = try SyncedCopy(file: file, eventTypes: [NoteAdded.self], onRebuild: record) {
      $0.registerNotes()
      $0.registerMigration("Create 'kept' table") {
        try $0.execute(
          sql: """
            CREATE TABLE kept (id INTEGER PRIMARY KEY) STRICT;
            INSERT INTO kept VALUES (1);
            CREATE TRIGGER keep BEFORE DELETE ON kept BEGIN SELECT RAISE(ABORT, 'kept'); END;
            """
        )
      }
    }
    try await expectEnd(of: copy) { try await $0.receive([added(1)]) }
    await #expect(throws: DatabaseError.self) {
      try await copy.apply(stream([added(1)]), startingAt: LogPosition(logID: "other", sequence: 0), to: position(1))
    }
    try await expectContents(of: copy, notes: [1], position: position(1))
    #expect(rebuilds.value.isEmpty)
  }

  @Test
  func rebuildEmptiesSharedTables() async throws {
    let copy = try SyncedCopy(file: file, eventTypes: [WorkflowAdded.self], onRebuild: record) { $0.registerSharedMigrations() }
    let event = LoggedEvent(sequence: 1, name: WorkflowAdded.name, payload: "{}")
    try await expectEnd(of: copy) { try await $0.receive([event]) }
    #expect(try await sharedRowCounts(in: copy) == [1, 1, 1])
    let start = LogPosition(logID: "other", sequence: 0)
    try await expectEnd(of: copy) { try await $0.apply(stream([]), startingAt: start, to: position(1)) }
    #expect(try await sharedRowCounts(in: copy) == [0, 0, 0])
    try await expectEnd(of: copy) { try await $0.apply(stream([event]), startingAt: start, to: start) }
    #expect(try await sharedRowCounts(in: copy) == [1, 1, 1])
  }

  @Test
  func rebuildRestartsGeneratedIDs() async throws {
    let copy = try SyncedCopy(file: file, eventTypes: [LineAdded.self], onRebuild: record) {
      $0.registerMigration("Create 'lines' table") {
        try $0.execute(sql: "CREATE TABLE lines (id INTEGER PRIMARY KEY AUTOINCREMENT, text TEXT NOT NULL) STRICT")
      }
    }
    let events = (1...2).map { LoggedEvent(sequence: $0, name: LineAdded.name, payload: "{}") }
    try await expectEnd(of: copy) { try await $0.receive(events) }
    try await expectEnd(of: copy) {
      try await $0.apply(stream(events), startingAt: LogPosition(logID: "other", sequence: 0), to: position(2))
    }
    #expect(try await copy.database.read { try Int.fetchAll($0, sql: "SELECT id FROM lines ORDER BY id") } == [1, 2])
  }

  @Test
  func observersSeeRebuiltTables() async throws {
    let copy = try open()
    try await expectEnd(of: copy) { try await $0.receive([added(1), added(2)]) }
    @FetchAll(Note.order(by: \.id), database: copy.database)
    var notes
    /// Runs until the suite's time limit if the observer never sees them.
    func waitForNotes(_ ids: [Int]) async throws {
      while notes.map(\.id) != ids { try await Task.sleep(for: .milliseconds(1)) }
    }
    try await waitForNotes([1, 2])
    let start = LogPosition(logID: "other", sequence: 0)
    try await expectEnd(of: copy) { try await $0.apply(stream([]), startingAt: start, to: position(2)) }
    try await waitForNotes([])
    try await expectEnd(of: copy) { try await $0.apply(stream([added(1, note: 7)]), startingAt: start, to: start) }
    try await waitForNotes([7])
  }

  @Test
  func neverWipesMatchingCopy() async throws {
    try await expectEnd { try await $0.receive([added(1), added(2)]) }
    try await expectEnd { try await $0.receive([], after: 2) }
    try await expectContents(of: open(), notes: [1, 2], position: position(2))
    #expect(rebuilds.value.isEmpty)
  }

  @Test
  func doesNotWipeCopyThatAnotherSyncChanged() async throws {
    let copy = try open()
    try await expectEnd(of: copy) { try await $0.receive([added(1), added(2)]) }
    await #expect(throws: SyncedCopyError.changedByAnotherSync) {
      try await copy.apply(stream([]), startingAt: LogPosition(logID: "other", sequence: 0), to: position(1))
    }
    try await expectContents(of: copy, notes: [1, 2], position: position(2))
    #expect(rebuilds.value.isEmpty)
  }

  @Test(arguments: [nil, position(1)])
  func refusesToStartAfterBeginningOfAnotherLog(from last: LogPosition?) async throws {
    let copy = try open()
    if last != nil { try await expectEnd(of: copy) { try await $0.receive([added(1)]) } }
    await #expect(throws: SyncedCopyError.missingEvents(after: 0, before: 6)) {
      try await copy.apply(stream([]), startingAt: LogPosition(logID: "other", sequence: 5), to: last)
    }
    try await expectContents(of: copy, notes: last == nil ? [] : [1], position: last)
  }

  @Test(arguments: TableChange.allCases)
  func rebuildsWhenTablesChanged(change: TableChange) async throws {
    let old = try SyncedCopy(file: file, eventTypes: [NoteAdded.self], onRebuild: record, registerTables: change.registerOldTables)
    let openNew = { [file, record] in
      try SyncedCopy(file: file, eventTypes: [NoteAdded.self], onRebuild: record, registerTables: change.registerNewTables)
    }
    try await expectEnd(of: old) { try await $0.receive([added(1), added(2)]) }
    let copy = try openNew()
    expectNoDifference(rebuilds.value, [.differentTables])
    try await expectContents(of: copy, notes: [], position: nil)
    try await expectEnd(of: copy) { try await $0.receive([added(1), added(2), added(3)]) }
    try await expectContents(of: openNew(), notes: [1, 2, 3], position: position(3))
    #expect(rebuilds.value.count == 1)
    let tables = try await copy.database.read { try String.fetchAll($0, sql: "SELECT name FROM sqlite_master WHERE type = 'table'") }
    expectNoDifference(Set(tables), Set(["grdb_migrations", "notes", "syncPosition"] + (change == .migrationAdded ? ["extras"] : [])))
  }

  /// The second one has the daemon's tables and migrations, as the daemon's own database does.
  @Test(arguments: [false, true])
  func refusesDatabaseThatIsNotACopy(hasSharedTables: Bool) throws {
    let other = try DatabaseQueue(path: file.path(percentEncoded: false))
    var migrator = DatabaseMigrator()
    if hasSharedTables { migrator.registerNotes() }
    migrator.registerMigration("Other") { try $0.execute(sql: "CREATE TABLE other (id INTEGER); INSERT INTO other VALUES (1)") }
    try migrator.migrate(other)
    #expect(throws: SyncedCopyError.notACopy(path: file.path(percentEncoded: false))) { try open() }
    #expect(try other.read { try Int.fetchAll($0, sql: "SELECT id FROM other") } == [1])
    #expect(rebuilds.value.isEmpty)
  }

  @Test
  func finishesCreationInterruptedAfterFirstTable() async throws {
    _ = try SyncedCopy(file: file, eventTypes: []) { _ in }
    try await expectContents(of: open(), notes: [], position: nil)
  }

  @Test
  func finishesCreationInterruptedBeforeFirstTable() async throws {
    try await DatabaseQueue(path: file.path(percentEncoded: false))
      .write { try $0.execute(sql: "CREATE TABLE grdb_migrations (identifier TEXT NOT NULL PRIMARY KEY)") }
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
    try SyncedCopy(file: file, eventTypes: [NoteAdded.self], onRebuild: record) { $0.registerNotes() }
  }

  private var record: @Sendable (RebuildReason) -> Void {
    { [rebuilds] reason in rebuilds.withValue { $0.append(reason) } }
  }

  private func sharedRowCounts(in copy: SyncedCopy) async throws -> [Int] {
    try await copy.database.read { db in
      try ["repos", "workflows", "workflowLabels"].map { try Int.fetchOne(db, sql: "SELECT count(*) FROM \($0)") ?? 0 }
    }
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

/// The event with this number, which adds the note with the same ID unless it is given another.
private func added(_ sequence: Int, note: Int? = nil) -> LoggedEvent {
  LoggedEvent(sequence: sequence, name: NoteAdded.name, payload: #"{"id":\#(note ?? sequence)}"#)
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
    if failsAfterChange == true { throw NoteFailure(text: "private words") }
  }
}

private struct NoteFailure: Error {
  var text: String
}

private struct WorkflowAdded: DaemonEvent {
  static let name = "test.workflowAdded"

  func apply(to db: Database) throws {
    try db.execute(
      sql: """
        INSERT INTO repos (id, name) VALUES ('repo', 'titan');
        INSERT INTO workflows (id, number, emoji, title, repoID, status, phase, nowLine, spend, turns, host, updatedAt)
          VALUES ('workflow', 1, '🐙', 'Title', 'repo', 'running', 'design', '', 0, 0, 'local', '2027-01-01');
        INSERT INTO workflowLabels (workflowID, label) VALUES ('workflow', 'bug');
        """
    )
  }
}

private struct LineAdded: DaemonEvent {
  static let name = "test.lineAdded"

  func apply(to db: Database) throws {
    try db.execute(sql: "INSERT INTO lines (text) VALUES ('')")
  }
}

enum TableChange: CaseIterable {
  case definitionEdited
  case migrationAdded
  case migrationRemoved

  func registerOldTables(in migrator: inout DatabaseMigrator) {
    migrator.registerNotes(definition: self == .definitionEdited ? #""id" INTEGER PRIMARY KEY, "text" TEXT"# : nil)
    if self == .migrationRemoved { migrator.registerExtras() }
  }

  func registerNewTables(in migrator: inout DatabaseMigrator) {
    migrator.registerNotes()
    if self == .migrationAdded { migrator.registerExtras() }
  }
}

extension DatabaseMigrator {
  fileprivate mutating func registerNotes(definition: String? = nil) {
    registerMigration("Create 'notes' table") {
      try $0.execute(sql: "CREATE TABLE notes (\(definition ?? #""id" INTEGER PRIMARY KEY"#)) STRICT")
    }
  }

  fileprivate mutating func registerExtras() {
    registerMigration("Create 'extras' table") { try $0.execute(sql: "CREATE TABLE extras (id INTEGER) STRICT") }
  }
}
