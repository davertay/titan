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
