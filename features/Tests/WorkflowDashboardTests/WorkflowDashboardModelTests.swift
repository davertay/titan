import CustomDump
import Dependencies
import Foundation
import Observation
import SQLiteData
import Testing
import WorkflowDatabase

@testable import WorkflowDashboard

extension BaseSuite {
  @MainActor
  @Suite(.timeLimit(.minutes(1)))
  struct WorkflowDashboardModelTests {
    @Dependency(\.defaultDatabase)
    var database

    @Test
    func emptyDatabaseShowsEverySectionInOrder() {
      let model = WorkflowDashboardModel()
      #expect(model.sections.map(\.title) == ["Needs You", "Running", "In Review", "Done", "Parked"])
      #expect(model.sections.allSatisfy { $0.rows.isEmpty })
    }

    @Test
    func groupsByStatus() throws {
      try insert(
        .mock(1, .parked),
        .mock(2, .done),
        .mock(3, .inReview),
        .mock(4, .running),
        .mock(5, .needsYou(.fault)),
        .mock(6, .needsYou(.question), updated: 1)
      )
      let model = WorkflowDashboardModel()
      expectNoDifference(
        numbers(in: model),
        [.needsYou: [5, 6], .running: [4], .inReview: [3], .done: [2], .parked: [1]]
      )
    }

    @Test(
      arguments: [
        (Workflow.Status.needsYou(.question), [2, 3, 4, 1]),
        (.running, [1, 3, 4, 2]),
        (.inReview, [1, 3, 4, 2]),
        (.done, [1, 3, 4, 2]),
        (.parked, [1, 3, 4, 2]),
      ]
    )
    func ordersByUpdatedAtThenNumber(status: Workflow.Status, expected: [Int]) throws {
      try insert(
        .mock(4, status, updated: 20),
        .mock(1, status, updated: 30),
        .mock(3, status, updated: 20),
        .mock(2, status, updated: 10)
      )
      let model = WorkflowDashboardModel()
      #expect(numbers(in: model)[status.name] == expected)
    }

    @Test
    func rowsHaveRepoNameAndSortedLabels() throws {
      let labeled = Workflow.mock(1, .running, updated: 1)
      let unlabeled = Workflow.mock(2, .running, repoID: UUID(-2))
      try insert(labeled, unlabeled)
      try database.write { db in
        try db.seed {
          WorkflowLabel(workflowID: UUID(-1), label: "security")
          WorkflowLabel(workflowID: UUID(-1), label: "billing")
        }
      }
      let model = WorkflowDashboardModel()
      expectNoDifference(
        model.sections.first { $0.status == .running }?.rows,
        [
          WorkflowRow(workflow: labeled, repoName: "ledger", labels: ["billing", "security"]),
          WorkflowRow(workflow: unlabeled, repoName: "docs", labels: []),
        ]
      )
    }

    @Test
    func updatesWhenDatabaseChanges() async throws {
      try insert(.mock(1, .running))
      let model = WorkflowDashboardModel()
      #expect(numbers(in: model)[.running] == [1])

      try await expectUpdate(of: model, to: [.running: [2, 1]]) {
        try insert(.mock(2, .running, updated: 1))
      }
      try await expectUpdate(of: model, to: [.running: [2], .done: [1]]) {
        try database.write { try Workflow.find(UUID(-1)).update { $0.status = .done }.execute($0) }
      }
      try await expectUpdate(of: model, to: [.done: [1]]) {
        try database.write { try Workflow.find(UUID(-2)).delete().execute($0) }
      }
    }

    private func insert(_ workflows: Workflow...) throws {
      try database.write { db in
        try Workflow.insert { workflows }.execute(db)
      }
    }

    private func numbers(in model: WorkflowDashboardModel) -> [Workflow.Status.Name: [Int]] {
      Dictionary(uniqueKeysWithValues: model.sections.map { ($0.status, $0.rows.map(\.workflow.number)) })
    }

    /// Fails if observers of `sections` aren't notified, and times out if it never reaches `expected`.
    private func expectUpdate(
      of model: WorkflowDashboardModel,
      to expected: [Workflow.Status.Name: [Int]],
      after change: () throws -> Void
    ) async throws {
      try await confirmation { confirm in
        withObservationTracking {
          _ = model.sections
        } onChange: {
          confirm()
        }
        try change()
        while numbers(in: model).filter({ !$0.value.isEmpty }) != expected {
          try await Task.sleep(for: .milliseconds(10))
        }
      }
    }
  }
}
