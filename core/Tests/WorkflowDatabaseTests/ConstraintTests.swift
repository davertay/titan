import Dependencies
import Foundation
import SQLiteData
import Testing

@testable import WorkflowDatabase

extension BaseSuite {
  @Suite
  struct ConstraintTests {
    @Dependency(\.defaultDatabase)
    var database

    @Test
    func needsYouRequiresReason() {
      expectConstraintFailure("attentionReason_only_when_needsYou") {
        try Workflow.find(UUID(-1)).update { $0.status.name = Workflow.Status.Name.needsYou }.execute($0)
      }
      expectConstraintFailure("attentionReason_only_when_needsYou") {
        try Workflow.find(UUID(-2)).update { $0.status.attentionReason = Workflow.AttentionReason?.none }.execute($0)
      }
    }

    @Test(arguments: Workflow.Status.Name.allCases.filter { $0 != .needsYou })
    func otherStatusesRejectReason(name: Workflow.Status.Name) {
      expectConstraintFailure("attentionReason_only_when_needsYou") {
        try Workflow.find(UUID(-2)).update { $0.status.name = name }.execute($0)
      }
    }

    @Test(
      arguments: [
        ("issuesCompleted", "issueProgress_paired"),
        ("issuesTotal", "issueProgress_paired"),
        ("linesAdded", "linesChanged_paired"),
        ("linesRemoved", "linesChanged_paired"),
        ("pullRequestNumber", "pullRequest_paired"),
        ("pullRequestChecks", "pullRequest_paired"),
      ]
    )
    func pairedColumnsRejectHalfAPair(column: String, constraint: String) {
      expectConstraintFailure(constraint) {
        try #sql("UPDATE \(Workflow.self) SET \(quote: column) = NULL WHERE \(Workflow.number) = 2").execute($0)
      }
      expectConstraintFailure(constraint) {
        try #sql("UPDATE \(Workflow.self) SET \(quote: column) = 1 WHERE \(Workflow.number) = 1").execute($0)
      }
    }

    @Test
    func pairedColumnsCanBeClearedTogether() throws {
      try database.write { db in
        try Workflow.find(UUID(-2))
          .update {
            $0.issueProgress = nil
            $0.linesChanged = nil
            $0.pullRequest = nil
          }
          .execute(db)
      }
      let workflow = try #require(try database.read { try Workflow.find(UUID(-2)).fetchOne($0) })
      #expect(workflow.issueProgress == nil)
      #expect(workflow.linesChanged == nil)
      #expect(workflow.pullRequest == nil)
    }

    @Test
    func numberIsUniqueAcrossRepos() {
      expectConstraintFailure("workflows.number") { db in
        try Repo.insert { Repo(id: UUID(-2), name: "docs") }.execute(db)
        try Workflow.insert {
          Workflow(
            id: UUID(-3),
            number: 1,
            emoji: "🦉",
            title: "Search",
            repoID: UUID(-2),
            status: .running,
            phase: .design,
            nowLine: "",
            spend: 0,
            turns: 0,
            host: "Laptop",
            updatedAt: Date(timeIntervalSince1970: 0)
          )
        }
        .execute(db)
      }
    }

    private func expectConstraintFailure(
      _ constraint: String,
      sourceLocation: SourceLocation = #_sourceLocation,
      _ write: (Database) throws -> Void
    ) {
      let error = #expect(throws: DatabaseError.self, sourceLocation: sourceLocation) {
        try database.write { try write($0) }
      }
      #expect(error?.resultCode == .SQLITE_CONSTRAINT, sourceLocation: sourceLocation)
      #expect(error?.message?.contains(constraint) == true, "\(error?.message ?? "")", sourceLocation: sourceLocation)
    }
  }
}
