import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing
import WorkflowDatabase

@testable import WorkflowDashboard

@Suite(
  .dependencies {
    try $0.bootstrapDatabase()
    try $0.defaultDatabase.write { db in
      try db.seed {
        Repo(id: UUID(-1), name: "ledger")
        Repo(id: UUID(-2), name: "docs")
      }
    }
  }
)
struct BaseSuite {}

extension Workflow {
  /// Updated `updated` seconds after a fixed date, with an id of `UUID(-number)`.
  static func mock(
    _ number: Int,
    _ status: Status,
    updated: TimeInterval = 0,
    repoID: Repo.ID = UUID(-1)
  ) -> Self {
    Workflow(
      id: UUID(-number),
      number: number,
      emoji: "🦊",
      title: "Workflow \(number)",
      repoID: repoID,
      status: status,
      phase: .design,
      nowLine: "",
      spend: 0,
      turns: 0,
      host: "Laptop",
      updatedAt: Date(timeIntervalSince1970: 1_234_567_890 + updated)
    )
  }
}
