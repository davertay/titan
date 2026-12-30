import CustomDump
import Dependencies
import Foundation
import SQLiteData
import Testing

@testable import WorkflowDatabase

extension BaseSuite {
  @Suite
  struct MigrationTests {
    @Dependency(\.defaultDatabase)
    var database

    @Test(
      .dependencies {
        try $0.bootstrapDatabase()
      }
    )
    func newDatabaseIsEmpty() throws {
      let counts = try database.read { db in
        try [Repo.fetchCount(db), Workflow.fetchCount(db), WorkflowLabel.fetchCount(db)]
      }
      #expect(counts == [0, 0, 0])
    }

    @Test
    func migratingAgainKeepsData() throws {
      try migrate(database)
      let workflows = try database.read { try Workflow.order(by: \.number).fetchAll($0) }
      expectNoDifference(workflows, [.minimal, .complete])
    }

    @Test
    func labelsRoundTrip() throws {
      let label = WorkflowLabel(workflowID: UUID(-1), label: "billing")
      try database.write { try WorkflowLabel.insert { label }.execute($0) }
      let labels = try database.read { try WorkflowLabel.fetchAll($0) }
      expectNoDifference(labels, [label])
    }
  }
}

@Suite
struct DatabaseFileTests {
  @Test(
    arguments: [
      ([:], "Titan.db", 1),
      (["TITAN_DEVELOPMENT_DATABASE": "0"], "Titan.db", 1),
      (["TITAN_DEVELOPMENT_DATABASE": "1"], "Titan-dev.db", 0),
    ]
  )
  func unknownMigrationOnlyErasesDevelopmentDatabase(
    environment: [String: String],
    expectedName: String,
    remainingRepos: Int
  ) throws {
    let directory = URL.temporaryDirectory.appending(component: UUID().uuidString)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }

    let name = databaseFileName(environment: environment)
    #expect(name == expectedName)
    let database = try DatabaseQueue(path: directory.appending(component: name).path(percentEncoded: false))
    try migrate(database)
    try database.write { db in
      try Repo.insert { Repo(id: UUID(-1), name: "ledger") }.execute(db)
    }
    try migrate(database)
    #expect(try database.read { try Repo.fetchCount($0) } == 1)

    var futureMigrator = DatabaseMigrator()
    futureMigrator.registerMigration("Newer version") { _ in }
    try futureMigrator.migrate(database)
    try migrate(database)
    #expect(try database.read { try Repo.fetchCount($0) } == remainingRepos)
  }
}
