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
  func copyIsRebuiltAfterDaemonDatabaseIsRecreated() async throws {
    let copy = try openCopy()
    try await withJournalDaemon { port, database in
      try await append(1...9, to: database)
      try await syncCopy(copy, upTo: 9, port: port)
    }
    let oldLogID = try await copy.position?.logID
    try FileManager.default.removeItem(at: daemonFile.url.deletingLastPathComponent())
    try await withJournalDaemon { port, database in
      try await append(11...15, to: database)
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(5, in: copy, ofLogOtherThan: oldLogID)
      try expectSameTables(copy, database)
      try await append(16...16, to: database)
      try await waitForEvent(6, in: copy)
      try expectSameTables(copy, database)
      try await stop(syncing)
    }
  }

  @Test
  func copyIsRebuiltAfterDaemonDatabaseIsRestoredFromBackup() async throws {
    let copy = try openCopy()
    let daemonFolder = daemonFile.url.deletingLastPathComponent()
    let backup = folder.appending(path: "backup")
    try await withJournalDaemon { _, database in
      try await append(1...3, to: database)
      try database.close()
    }
    try FileManager.default.copyItem(at: daemonFolder, to: backup)
    try await withJournalDaemon { port, database in
      try await append(4...9, to: database)
      try await syncCopy(copy, upTo: 9, port: port)
    }
    try FileManager.default.removeItem(at: daemonFolder)
    try FileManager.default.moveItem(at: backup, to: daemonFolder)
    try await withJournalDaemon { port, database in
      let syncing = try await startSyncing(copy, port: port)
      try await poll { try await copy.position?.sequence == 3 }
      try expectSameTables(copy, database)
      try await stop(syncing)
    }
  }

  @Test
  func copyIsRebuiltAfterRestoredDatabaseOvertakesClientCursor() async throws {
    let copy = try openCopy()
    let daemonFolder = daemonFile.url.deletingLastPathComponent()
    let backup = folder.appending(path: "backup")
    try await withJournalDaemon { _, database in
      try await append(1...3, to: database)
      try database.close()
    }
    try FileManager.default.copyItem(at: daemonFolder, to: backup)
    try await withJournalDaemon { port, database in
      try await append(4...9, to: database)
      try await syncCopy(copy, upTo: 9, port: port)
    }
    let oldLogID = try await copy.position?.logID

    try FileManager.default.removeItem(at: daemonFolder)
    try FileManager.default.moveItem(at: backup, to: daemonFolder)
    try await withJournalDaemon { port, database in
      try await database.writer.write {
        try $0.execute(sql: "UPDATE logIdentity SET id = ?", arguments: [UUID().uuidString])
      }
      try await append(104...112, to: database)
      let syncing = try await startSyncing(copy, port: port)
      try await waitForEvent(12, in: copy)
      #expect(try await copy.position?.logID != oldLogID)
      try expectSameTables(copy, database)
      try await stop(syncing)
    }
  }

  @Test
  func copyReplaysOlderStoredEventFixturesToMatchDaemonTables() async throws {
    try await withJournalDaemon { port, database in
      try await database.writer.write { db in
        let events = [
          ("test.journalExtended", #"{"number":1}"#),
          ("test.journalExtended", #"{"number":2}"#),
          ("test.journalCleared", "{}"),
          ("test.journalExtended", #"{"number":10}"#),
          ("test.journalExtended", #"{"number":17}"#),
        ]
        for (name, payload) in events {
          try db.execute(
            sql: "INSERT INTO events (name, payload, createdAt) VALUES (?, ?, ?)",
            arguments: [name, payload, Date(timeIntervalSince1970: 1_234_567_890)]
          )
        }
        try db.execute(sql: "INSERT INTO journal (id, text) VALUES (3, '10,17,')")
      }
      let copy = try openCopy(eventTypes: [JournalExtended.self, JournalCleared.self])
      try await syncCopy(copy, upTo: 5, port: port)
      try expectSameTables(copy, database)
    }
  }

  @Test
  func copyIsNotWipedUntilDaemonAnswers() async throws {
    let copy = try openCopy()
    try await withJournalDaemon { port, database in
      try await append(1...3, to: database)
      try await syncCopy(copy, upTo: 3, port: port)
    }
    let position = try await copy.position
    try FileManager.default.removeItem(at: daemonFile.url.deletingLastPathComponent())
    try await withJournalDaemon { port, _ in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      await client.close()
      await #expect(throws: DaemonClientError.disconnected) { try await copy.sync(with: client) }
    }
    #expect(try await copy.position == position)
    expectNoDifference(try entries(in: copy.database), expectedEntries(upTo: 3))
  }

  @Test
  func clientStartsBeforeDaemonAndReconnectsAfterRestart() async throws {
    let port = try LockIsolated(freePort())
    let clock = TestClock()
    let copy = try openCopy()
    let client = makeSyncClient(copy, clock: clock) {
      try await DaemonClient(settings: ConnectionSettings(port: port.value, token: testToken))
    }
    try await waitForState(of: client) { $0.connection.reason == .connection(.unreachable(port: port.value)) }

    try await withJournalDaemon { daemonPort, database in
      try await append(1...3, to: database)
      port.setValue(daemonPort)
      try await waitUntilConnected(client, advancing: clock)
      try await append(4...60, to: database)
      try await waitForEvent(60, in: copy)
      try expectSameTables(copy, database)
    }
    try await waitForState(of: client) { $0.connection != .connected }
    try await withJournalDaemon { daemonPort, database in
      try await append(61...70, to: database)
      port.setValue(daemonPort)
      try await waitUntilConnected(client, advancing: clock)
      try await waitForEvent(70, in: copy)
      try expectSameTables(copy, database)

      #expect(database.logGrowth.listenerCount == 1)
      await client.stop()
      try await poll { database.logGrowth.listenerCount == 0 }
    }
  }

  @Test
  func clientPicksUpCorrectedTokenAfterRefusal() async throws {
    try await withJournalDaemon { port, _ in
      let token = LockIsolated(ClientToken(rawValue: "wrong-token")!)
      let clock = TestClock()
      let client = try makeSyncClient(openCopy(), clock: clock) {
        try await DaemonClient(settings: ConnectionSettings(port: port, token: token.value))
      }
      try await waitForState(of: client) { $0.connection.reason == .connection(.tokenRefused) }
      token.setValue(testToken)
      try await waitUntilConnected(client, advancing: clock)
      await client.stop()
    }
  }

  @Test
  func updatedClientCarriesOnAfterUnknownEvent() async throws {
    try await withJournalDaemon { port, database in
      let connections = LockIsolated<[DaemonClient]>([])
      let connect: SyncClient.Connect = {
        let connection = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
        connections.withValue { $0.append(connection) }
        return connection
      }
      try await append(1...5, to: database)
      try await EventLog(database: database, types: [JournalCleared.self]).write { try $0.append(JournalCleared()) }
      try await append(7...9, to: database)

      let oldCopy = try openCopy()
      let oldClient = SyncClient(copy: oldCopy, connect: connect)
      try await waitForState(of: oldClient) { $0.unappliedEvent != nil }
      let unapplied = UnappliedEvent(sequence: 6, name: JournalCleared.name, problem: .unknownType)
      expectNoDifference(oldClient.state, SyncState(connection: .connected, unappliedEvent: unapplied))
      #expect(try await oldCopy.position?.sequence == 5)
      expectNoDifference(try entries(in: oldCopy.database), expectedEntries(upTo: 5))
      try await poll { database.logGrowth.listenerCount == 0 }
      #expect(try await connections.value[0].status().clients == 1)
      await oldClient.stop()

      let newCopy = try openCopy(eventTypes: [JournalExtended.self, JournalCleared.self])
      #expect(try await newCopy.position?.sequence == 5)
      let newClient = SyncClient(copy: newCopy, connect: connect)
      try await waitForEvent(9, in: newCopy)
      try expectSameTables(newCopy, database)
      #expect(newClient.state == SyncState(connection: .connected))
      await newClient.stop()
    }
  }

  private func waitForState(of client: SyncClient, where matches: (SyncState) -> Bool) async throws {
    for await state in client.states where matches(state) { return }
    Issue.record("The client stopped as \(client.state)")
  }

  private func withJournalDaemon<Result: Sendable>(_ body: (Int, DaemonDatabase) async throws -> Result) async throws -> Result {
    var migrator = DatabaseMigrator.daemon
    migrator.registerJournal()
    return try await withDaemonAndDatabase(file: daemonFile, migrator: migrator, body)
  }

  private func openCopy(eventTypes: [any DaemonEvent.Type] = [JournalExtended.self]) throws -> SyncedCopy {
    try SyncedCopy(file: folder.appending(path: "copy.sqlite"), eventTypes: eventTypes) { $0.registerJournal() }
  }

  private func startSyncing(_ copy: SyncedCopy, port: Int) async throws -> Task<Void, any Error> {
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    return Task { try await copy.sync(with: client) }
  }

  private func syncCopy(_ copy: SyncedCopy, upTo sequence: Int, port: Int) async throws {
    let syncing = try await startSyncing(copy, port: port)
    try await waitForEvent(sequence, in: copy)
    try await stop(syncing)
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

  private func waitForEvent(_ sequence: Int, in copy: SyncedCopy, ofLogOtherThan oldLogID: String? = nil) async throws {
    try await poll {
      guard let position = try await copy.position else { return false }
      return position.logID != oldLogID && position.sequence >= sequence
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

extension ConnectionState {
  fileprivate var reason: DisconnectionReason? {
    if case .disconnected(_, let reason) = self { reason } else { nil }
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
  var note: String? = nil

  func apply(to db: Database) throws {
    try db.execute(
      sql: "INSERT INTO journal (id, text) VALUES (?, ?) ON CONFLICT (id) DO UPDATE SET text = text || excluded.text",
      arguments: [number % Self.entryCount, "\(number),"]
    )
  }
}

private struct JournalCleared: DaemonEvent {
  static let name = "test.journalCleared"

  func apply(to db: Database) throws {
    try db.execute(sql: "DELETE FROM journal")
  }
}

extension DatabaseMigrator {
  fileprivate mutating func registerJournal() {
    registerMigration("Create 'journal' table") {
      try $0.execute(sql: "CREATE TABLE journal (id INTEGER PRIMARY KEY, text TEXT NOT NULL) STRICT")
    }
  }
}
