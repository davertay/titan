import CustomDump
import Dependencies
import Foundation
import SQLiteData
import Testing

@testable import WorkflowDatabase

extension BaseSuite {
  @Suite
  struct StatusTests {
    @Dependency(\.defaultDatabase)
    var database

    static let mappings: [(Workflow.Status, String, String?)] = [
      (.needsYou(.question), "needsYou", "question"),
      (.needsYou(.flaggedReview), "needsYou", "flaggedReview"),
      (.needsYou(.parkedDiscovery), "needsYou", "parkedDiscovery"),
      (.needsYou(.fault), "needsYou", "fault"),
      (.needsYou(.readyToTry), "needsYou", "readyToTry"),
      (.running, "running", nil),
      (.inReview, "inReview", nil),
      (.done, "done", nil),
      (.parked, "parked", nil),
    ]

    @Test(arguments: mappings)
    func writesColumns(status: Workflow.Status, name: String, reason: String?) throws {
      try database.write { db in
        for id in [UUID(-1), UUID(-2)] {
          try Workflow.find(id).update { $0.status = status }.execute(db)
        }
      }
      let rows = try database.read { db in
        try #sql(#"SELECT "status", "attentionReason" FROM "workflows""#, as: (String, String?).self).fetchAll(db)
      }
      #expect(rows.count == 2)
      for row in rows {
        #expect(row.0 == name)
        #expect(row.1 == reason)
      }
    }

    @Test(arguments: mappings)
    func readsColumns(status: Workflow.Status, name: String, reason: String?) throws {
      try database.write { db in
        try #sql(#"UPDATE "workflows" SET "status" = \#(bind: name), "attentionReason" = \#(bind: reason)"#).execute(db)
      }
      let workflows = try database.read { try Workflow.order(by: \.number).fetchAll($0) }
      var expected = [Workflow.minimal, .complete]
      expected[0].status = status
      expected[1].status = status
      expectNoDifference(workflows, expected)
    }

    @Test
    func filtersByStatusName() throws {
      let workflows = try database.read { db in
        try Workflow.where { $0.status.name.eq(Workflow.Status.Name.needsYou) }.fetchAll(db)
      }
      expectNoDifference(workflows, [.complete])
    }

    @Test
    func rejectsInvalidCombinations() {
      #expect(throws: InvalidStatus.self) {
        try Workflow.Status(name: .needsYou, attentionReason: nil)
      }
      for name in Workflow.Status.Name.allCases where name != .needsYou {
        #expect(throws: InvalidStatus.self) {
          try Workflow.Status(name: name, attentionReason: .fault)
        }
      }
    }
  }
}
