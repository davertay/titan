import Design
import Foundation
import Testing
import WorkflowDatabase

@testable import WorkflowCard

@MainActor
@Suite
struct WorkflowCardModelTests {
  @Test
  func displayStateFollowsTheRow() {
    var row = WorkflowRow(
      workflow: Workflow(
        id: UUID(),
        number: 1234,
        emoji: "🦊",
        title: "Retry policy",
        repoID: UUID(),
        status: .running,
        phase: .execute,
        nowLine: "",
        spend: 0,
        turns: 0,
        host: "Laptop",
        updatedAt: Date(timeIntervalSince1970: 1_234_567_890)
      ),
      repoName: "ledger",
      labels: []
    )
    let model = WorkflowCardModel(row: row)
    #expect(model.emoji == "🦊")
    #expect(model.title == "Retry policy")
    #expect(model.number == "#1234")
    #expect(model.statusColor == Palette.running)
    #expect(model.phaseBar == PhaseBar(phase: .execute, status: .running))

    row.workflow.status = .parked
    row.workflow.phase = .review
    model.row = row
    #expect(model.statusColor == Palette.parked)
    #expect(model.phaseBar == PhaseBar(phase: .review, status: .parked))
  }

  @Test
  func variantsCoverEveryStatusAndPhase() {
    let workflows = WorkflowCardVariantsView.rows.map(\.workflow)
    #expect(Set(workflows.map(\.status.name)) == Set(Workflow.Status.Name.allCases))
    #expect(Set(workflows.map(\.phase)) == Set(Workflow.Phase.allCases))
  }
}
