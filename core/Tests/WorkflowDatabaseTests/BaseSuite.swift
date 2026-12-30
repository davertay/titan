import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import WorkflowDatabase

@Suite(
  .dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
      try db.seed {
        Repo(id: UUID(-1), name: "ledger")
        Workflow.minimal
        Workflow.complete
      }
    }
  }
)
struct BaseSuite {}

extension Workflow {
  static let minimal = Workflow(
    id: UUID(-1),
    number: 1,
    emoji: "🦊",
    title: "Round totals",
    repoID: UUID(-1),
    status: .running,
    phase: .design,
    nowLine: "Designing",
    spend: 0,
    turns: 0,
    host: "Laptop",
    updatedAt: Date(timeIntervalSince1970: 1_234_567_890)
  )

  static let complete = Workflow(
    id: UUID(-2),
    number: 2,
    emoji: "🐙",
    title: "Export invoices",
    repoID: UUID(-1),
    kind: .feature,
    status: .needsYou(.flaggedReview),
    phase: .review,
    nowLine: "Flagged review: touches a migration",
    issueProgress: IssueProgress(completed: 3, total: 5),
    linesChanged: LinesChanged(added: 120, removed: 8),
    spend: 4.25,
    turns: 31,
    host: "Sprite",
    agentSeconds: 4_200,
    pullRequest: PullRequest(number: 418, checks: .failing),
    updatedAt: Date(timeIntervalSince1970: 1_234_567_900)
  )
}
