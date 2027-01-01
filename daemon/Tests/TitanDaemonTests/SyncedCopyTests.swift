import ClientProtocol
import CustomDump
import DaemonClient
import DaemonEvents
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import DaemonStore
@testable import DaemonSync
@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = TestClock()
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
final class SyncedCopyTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var daemonFile: DatabaseFile { DatabaseFile(url: folder.appending(path: "daemon/daemon.sqlite")) }

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func newCopyCatchesUpThenFollows() async throws {
    try await withJournalDaemon { port, database in
      try await append(1...120, to: database)
      let copy = try openCopy()
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(120, in: copy)
      try expectSameTables(copy, database)
      for number in 121...123 {
        try await append(number...number, to: database)
        try await waitForEvent(number, in: copy)
        try expectSameTables(copy, database)
      }
      try await stop(syncing)
    }
  }

  @Test
  func reopenedCopyCatchesUpOnWhatItMissedWhileDaemonRestarted() async throws {
    try await withJournalDaemon { port, database in
      try await append(1...3, to: database)
      let copy = try openCopy()
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(3, in: copy)
      try await stop(syncing)
      try await append(4...60, to: database)
    }
    try await withJournalDaemon { port, database in
      try await append(61...70, to: database)
      let copy = try openCopy()
      #expect(try await copy.position?.sequence == 3)
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(70, in: copy)
      try expectSameTables(copy, database)
      try await stop(syncing)
    }
  }

  @Test
  func stoppingDuringCatchUpNeitherLosesNorRepeatsEvents() async throws {
    try await withJournalDaemon { port, database in
      let count = 2000
      try await append(1...count, to: database)
      var stops = 0
      var last = 0
      while last < count {
        let copy = try openCopy()
        let syncing = try await startSyncing(copy, port: port)
        try await waitForEvent(last + 1, in: copy)
        try await stop(syncing)
        last = try #require(try await copy.position).sequence
        expectNoDifference(try entries(in: copy.database), expectedEntries(upTo: last))
        if last < count { stops += 1 }
      }
      #expect(stops > 0)
      try expectSameTables(openCopy(), database)
    }
  }

  @Test
  func droppedConnectionEndsSyncingWithError() async throws {
    let copy = try openCopy()
    let syncing = try await withJournalDaemon { port, database in
      try await append(1...3, to: database)
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(3, in: copy)
      return syncing
    }
    await #expect(throws: DaemonClientError.disconnected) { try await syncing.value }
    #expect(try await copy.position?.sequence == 3)
  }

  @Test
  func recreatedDaemonDatabaseEndsSyncingAndLeavesCopyUnchanged() async throws {
    let copy = try openCopy()
    try await withJournalDaemon { port, database in
      try await append(1...3, to: database)
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(3, in: copy)
      try await stop(syncing)
    }
    let position = try await copy.position
    try FileManager.default.removeItem(at: daemonFile.url.deletingLastPathComponent())
    try await withJournalDaemon { port, database in
      try await append(1...5, to: database)
      let syncing = try await startSyncing(copy, port: port)
      await #expect(throws: SyncedCopyError.differentLog) { try await syncing.value }
    }
    #expect(try await copy.position == position)
    expectNoDifference(try entries(in: copy.database), expectedEntries(upTo: 3))
  }

  private func withJournalDaemon<Result: Sendable>(_ body: (Int, DaemonDatabase) async throws -> Result) async throws -> Result {
    var migrator = DatabaseMigrator.daemon
    migrator.registerJournal()
    return try await withDaemonAndDatabase(file: daemonFile, migrator: migrator, body)
  }

  private func openCopy() throws -> SyncedCopy {
    try SyncedCopy(file: folder.appending(path: "copy.sqlite"), eventTypes: [JournalExtended.self]) { $0.registerJournal() }
  }

  private func startSyncing(_ copy: SyncedCopy, port: Int) async throws -> Task<Void, any Error> {
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    return Task { try await copy.sync(with: client) }
  }

  private func stop(_ syncing: Task<Void, any Error>) async throws {
    syncing.cancel()
    await #expect(throws: CancellationError.self) { try await syncing.value }
  }

  private func append(_ numbers: ClosedRange<Int>, to database: DaemonDatabase) async throws {
    try await EventLog(database: database, types: [JournalExtended.self])
      .write { transaction in
        for number in numbers { try transaction.append(JournalExtended(number: number)) }
      }
  }

  /// Runs until the suite's time limit if the event never arrives.
  private func waitForEvent(_ sequence: Int, in copy: SyncedCopy) async throws {
    while try await copy.position?.sequence ?? 0 < sequence {
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  private func entries(in database: any DatabaseReader) throws -> [JournalEntry] {
    try database.read { try JournalEntry.order(by: \.id).fetchAll($0) }
  }

  private func expectSameTables(_ copy: SyncedCopy, _ database: DaemonDatabase) throws {
    expectNoDifference(try entries(in: copy.database), try entries(in: database.writer))
  }

  private func expectedEntries(upTo last: Int) -> [JournalEntry] {
    (0..<JournalExtended.entryCount)
      .compactMap { id in
        let numbers = (1...last).filter { $0 % JournalExtended.entryCount == id }
        return numbers.isEmpty ? nil : JournalEntry(id: id, text: numbers.map { "\($0)," }.joined())
      }
  }
}

@Table("journal")
private struct JournalEntry: Hashable, Sendable {
  let id: Int
  var text: String
}

/// Adds its number to the end of an entry, so a lost, repeated or misplaced event leaves a different text.
private struct JournalExtended: DaemonEvent {
  static let name = "test.journalExtended"
  static let entryCount = 7
  var number: Int

  func apply(to db: Database) throws {
    try db.execute(
      sql: "INSERT INTO journal (id, text) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET text = text || excluded.text",
      arguments: [number % Self.entryCount, "\(number),"]
    )
  }
}

extension DatabaseMigrator {
  fileprivate mutating func registerJournal() {
    registerMigration("Create 'journal' table") {
      try $0.execute(sql: "CREATE TABLE journal (id INTEGER PRIMARY KEY, text TEXT NOT NULL) STRICT")
    }
  }
}
