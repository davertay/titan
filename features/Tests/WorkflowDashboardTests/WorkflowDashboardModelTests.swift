import CustomDump
import Dependencies
import Foundation
import Observation
import SQLiteData
import Testing
import WorkflowDatabase

@testable import WorkflowCard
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
      #expect(model.sections.allSatisfy { $0.cards.isEmpty })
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
        (.running, [1, 4, 3, 2]),
        (.inReview, [1, 4, 3, 2]),
        (.done, [1, 4, 3, 2]),
        (.parked, [1, 4, 3, 2]),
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
    func rowsHaveRepoNameAndLabelsInStableOrder() throws {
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
        model.sections.first { $0.status == .running }?.cards.map(\.row),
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

    @Test
    func changedWorkflowKeepsItsCard() async throws {
      try insert(.mock(1, .running), .mock(2, .running, updated: 1))
      let model = WorkflowDashboardModel()
      let card = try #require(findCard(1, in: model))
      let otherCard = try #require(findCard(2, in: model))

      try await database.write { try Workflow.find(UUID(-1)).update { $0.title = "Renamed" }.execute($0) }
      try await wait { card.row.workflow.title == "Renamed" }
      #expect(findCard(1, in: model) === card)

      try await expectUpdate(of: model, to: [.running: [2], .parked: [1]]) {
        try database.write { try Workflow.find(UUID(-1)).update { $0.status = .parked }.execute($0) }
      }
      #expect(card.row.workflow.status == .parked)
      #expect(findCard(1, in: model) === card)
      #expect(findCard(2, in: model) === otherCard)
    }

    @Test
    func removedCardIsReleased() async throws {
      try insert(.mock(1, .running), .mock(2, .running))
      let model = WorkflowDashboardModel()
      weak let removed = findCard(1, in: model)
      #expect(removed != nil)
      try await expectUpdate(of: model, to: [.running: [2]]) {
        try database.write { try Workflow.find(UUID(-1)).delete().execute($0) }
      }
      #expect(removed == nil)
    }

    @Test
    func tappingCardReportsItsWorkflow() async throws {
      try insert(.mock(1, .running), .mock(2, .done))
      let model = WorkflowDashboardModel()
      var tapped: [Workflow.ID] = []
      model.onWorkflowTapped = { tapped.append($0) }

      try #require(findCard(2, in: model)).cardTapped()
      #expect(tapped == [UUID(-2)])

      try await expectUpdate(of: model, to: [.running: [3, 1], .done: [2]]) {
        try insert(.mock(3, .running, updated: 1))
      }
      try #require(findCard(3, in: model)).cardTapped()
      #expect(tapped == [UUID(-2), UUID(-3)])
    }

    @Test
    func searchTextLeavesSectionsUnchanged() throws {
      try insert(.mock(1, .running), .mock(2, .done), .mock(3, .needsYou(.question)))
      let model = WorkflowDashboardModel()
      #expect(model.searchText == "")
      let sections = model.sections
      model.searchText = "no match"
      expectNoDifference(model.sections, sections)
    }

    @Test
    func groupingLeavesSectionsUnchanged() throws {
      try insert(.mock(1, .running), .mock(2, .running, repoID: UUID(-2)))
      let model = WorkflowDashboardModel()
      #expect(model.grouping == .flat)
      let sections = model.sections
      model.grouping = .byRepo
      expectNoDifference(model.sections, sections)
    }

    private func findCard(_ number: Int, in model: WorkflowDashboardModel) -> WorkflowCardModel? {
      model.sections.flatMap(\.cards).first { $0.row.workflow.number == number }
    }

    private func wait(until condition: () -> Bool) async throws {
      while !condition() {
        try await Task.sleep(for: .milliseconds(10))
      }
    }

    private func insert(_ workflows: Workflow...) throws {
      try database.write { db in
        try Workflow.insert { workflows }.execute(db)
      }
    }

    private func numbers(in model: WorkflowDashboardModel) -> [Workflow.Status.Name: [Int]] {
      Dictionary(uniqueKeysWithValues: model.sections.map { ($0.status, $0.cards.map(\.row.workflow.number)) })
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
        try await wait { numbers(in: model).filter { !$0.value.isEmpty } == expected }
      }
    }
  }
}
