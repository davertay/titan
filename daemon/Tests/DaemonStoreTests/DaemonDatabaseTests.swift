import CustomDump
import Foundation
import SQLiteData
import Testing
import WorkflowDatabase

@testable import DaemonStore

@Suite
final class DaemonDatabaseTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let file: DatabaseFile

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    file = DatabaseFile(url: folder.appending(path: "Titan/daemon.sqlite"))
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func createsPrivateFilesAndFolder() throws {
    let database = try DaemonDatabase(file: file)
    let titanFolder = file.url.deletingLastPathComponent().path
    let names = try FileManager.default.contentsOfDirectory(atPath: titanFolder)
    #expect(Set(names).isSuperset(of: ["daemon.sqlite", "daemon.sqlite-wal"]))
    #expect(try permissions(titanFolder) == 0o700)
    for name in names {
      #expect(try permissions("\(titanFolder)/\(name)") == 0o600, "\(name)")
    }
    try database.close()
  }

  @Test
  func flushesEachCommitToDisk() throws {
    let database = try DaemonDatabase(file: file)
    let synchronous = try database.writer.writeWithoutTransaction { try Int.fetchOne($0, sql: "PRAGMA synchronous") }
    let fullfsync = try database.writer.writeWithoutTransaction { try Int.fetchOne($0, sql: "PRAGMA fullfsync") }
    #expect(synchronous == 2)
    #expect(fullfsync == 1)
  }

  @Test
  func reopeningKeepsData() throws {
    try createNotes()
    let database = try DaemonDatabase(file: file, migrator: notesMigrator)
    #expect(try notes(in: database) == ["kept"])
  }

  @Test
  func newDatabaseHasSharedTables() throws {
    try expectSharedTables(in: DaemonDatabase(file: file))
  }

  @Test
  func databaseFromBeforeSharedTablesGainsThemAndKeepsData() throws {
    let event = EventRecord(sequence: 1, name: "note.added", payload: "{}", createdAt: now)
    try createOldDatabase(upTo: "Create 'commandResults' table", withSharedTables: false) { db in
      #expect(try !db.tableExists("repos"))
      try EventRecord.insert { event }.execute(db)
    }

    let database = try DaemonDatabase(file: file)
    try expectSharedTables(in: database)
    expectNoDifference(try database.writer.read { try EventRecord.fetchAll($0) }, [event])
  }

  @Test
  func databaseFromBeforeEventNumbersKeepsCommandResults() throws {
    try createOldDatabase(upTo: "Create 'commandResults' table", withSharedTables: true) {
      try $0.execute(sql: "INSERT INTO commandResults VALUES ('a', 'note.add', 'hash', '{}', '2009-02-13 23:31:30.000')")
    }

    let database = try DaemonDatabase(file: file)
    expectNoDifference(
      try database.writer.read { try CommandRecord.fetchAll($0) },
      [CommandRecord(commandID: "a", command: "note.add", contentHash: "hash", outcome: "{}", lastEvent: nil, createdAt: now)]
    )
  }

  @Test
  func logIDSurvivesReopeningButNotRecreating() throws {
    func logIDs() throws -> [String] {
      let database = try DaemonDatabase(file: file)
      defer { try? database.close() }
      return try database.writer.read { try LogIdentity.select(\.id).fetchAll($0) }
    }
    let original = try logIDs()
    #expect(original.count == 1)
    #expect(original.first?.isEmpty == false)
    #expect(try logIDs() == original)
    try FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
    let recreated = try logIDs()
    #expect(recreated.count == 1)
    #expect(recreated != original)
  }

  @Test
  func databaseFromBeforeLogIDsGainsOneAndKeepsEvents() throws {
    let event = EventRecord(sequence: 1, name: "note.added", payload: "{}", createdAt: now)
    try createOldDatabase(upTo: "Add 'lastEvent' to 'commandResults'", withSharedTables: true) {
      try EventRecord.insert { event }.execute($0)
    }

    let database = try DaemonDatabase(file: file)
    #expect(try database.writer.read { try LogIdentity.fetchCount($0) } == 1)
    expectNoDifference(try database.writer.read { try EventRecord.fetchAll($0) }, [event])
  }

  @Test
  func refusesFileInUseUntilClosed() throws {
    let first = try DaemonDatabase(file: file)
    let link = DatabaseFile(url: folder.appending(path: "link.sqlite"))
    try FileManager.default.createSymbolicLink(at: link.url, withDestinationURL: file.url)
    for other in [file, link] {
      let error = #expect(throws: DaemonDatabaseError.self) { try DaemonDatabase(file: other) }
      #expect(error == .inUse(path: other.path))
      #expect(error?.localizedDescription.contains(other.path) == true)
    }
    try first.close()
    _ = try DaemonDatabase(file: file)
  }

  @Test
  func refusesDatabaseFromNewerVersion() throws {
    try createNotes()
    let error = #expect(throws: DaemonDatabaseError.self) { try DaemonDatabase(file: self.file) }
    #expect(error == .newerVersion(path: file.path))
    #expect(error?.localizedDescription.contains(file.path) == true)
    #expect(try notes(in: DaemonDatabase(file: file, migrator: notesMigrator)) == ["kept"])
  }

  @Test
  func failedMigrationKeepsData() throws {
    try createNotes()
    var migrator = notesMigrator
    migrator.registerMigration("Broken") { db in
      try db.execute(sql: "DELETE FROM notes; INSERT INTO missing VALUES (1)")
    }
    let error = #expect(throws: DaemonDatabaseError.self) { try DaemonDatabase(file: self.file, migrator: migrator) }
    guard case .notMigrated(file.path, _) = error else {
      Issue.record("Unexpected error: \(String(describing: error))")
      return
    }
    #expect(error?.localizedDescription.contains(file.path) == true)
    #expect(try notes(in: DaemonDatabase(file: file, migrator: notesMigrator)) == ["kept"])
  }

  @Test
  func reportsFileThatCannotBeCreated() throws {
    try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
    let error = #expect(throws: DaemonDatabaseError.self) { try DaemonDatabase(file: self.file) }
    guard case .notOpened(file.path, _) = error else {
      Issue.record("Unexpected error: \(String(describing: error))")
      return
    }
    #expect(error?.localizedDescription.contains(file.path) == true)
  }

  private func createOldDatabase(
    upTo lastMigration: String,
    withSharedTables: Bool,
    addRows: (Database) throws -> Void
  ) throws {
    try file.createIfMissing()
    let old = try DatabasePool(path: file.path)
    try DatabaseMigrator.daemon.migrate(old, upTo: lastMigration)
    if withSharedTables { try sharedMigrator.migrate(old) }
    try old.write(addRows)
    try old.close()
  }

  private func expectSharedTables(in database: DaemonDatabase, sourceLocation: SourceLocation = #_sourceLocation) throws {
    let shared = try DatabaseQueue()
    try sharedMigrator.migrate(shared)
    let expected = try shared.read(tableDefinitions)
    #expect(!expected.isEmpty, sourceLocation: sourceLocation)
    #expect(try database.writer.read(tableDefinitions).isSuperset(of: expected), sourceLocation: sourceLocation)
  }

  private func tableDefinitions(_ db: Database) throws -> Set<String> {
    try Set(String.fetchAll(db, sql: "SELECT sql FROM sqlite_master WHERE sql IS NOT NULL"))
  }

  private var sharedMigrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerSharedMigrations()
    return migrator
  }

  private var notesMigrator: DatabaseMigrator {
    var migrator = DatabaseMigrator.daemon
    migrator.registerMigration("Create 'notes' table") { try $0.execute(sql: "CREATE TABLE notes (text TEXT NOT NULL)") }
    return migrator
  }

  private func createNotes() throws {
    let database = try DaemonDatabase(file: file, migrator: notesMigrator)
    try database.writer.write { try $0.execute(sql: "INSERT INTO notes VALUES ('kept')") }
    try database.close()
  }

  private func notes(in database: DaemonDatabase) throws -> [String] {
    try database.writer.read { try String.fetchAll($0, sql: "SELECT text FROM notes") }
  }

  private func permissions(_ path: String) throws -> Int? {
    try FileManager.default.attributesOfItem(atPath: path)[.posixPermissions] as? Int
  }
}
