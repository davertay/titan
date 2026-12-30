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
  func detailsFollowTheRow() {
    let model = WorkflowCardModel(
      row: .preview(kind: .bug, status: .needsYou(.fault), nowLine: "Tooling fault: retry", labels: ["p1"])
    )
    #expect(model.nowLine == NowLine(text: "Tooling fault: retry", status: .needsYou(.fault)))
    #expect(model.kind == .bug)
    #expect(model.repoName == "ledger-api")
  }

  @Test
  func labelsAreAlphabetical() {
    let model = WorkflowCardModel(row: .preview(labels: ["sync", "Perf", "ios", "agent"]))
    #expect(model.labels == ["agent", "ios", "Perf", "sync"])
  }

  @Test(
    arguments: [
      (.needsYou(.question), 0.05, false),
      (.running, 0.05, false),
      (.inReview, 0.05, false),
      (.done, 0.11, false),
      (.parked, 0, true),
    ] as [(Workflow.Status, Double, Bool)]
  )
  func cardStyleFollowsTheStatus(status: Workflow.Status, tint: Double, hasDashedBorder: Bool) {
    let model = WorkflowCardModel(row: .preview(status: status))
    #expect(model.tint == tint)
    #expect(model.hasDashedBorder == hasDashedBorder)
  }

  @Test
  func variantsCoverEveryStatusReasonPhaseAndKind() {
    let workflows = WorkflowCardVariantsView.rows.map(\.workflow)
    #expect(Set(workflows.map(\.status.name)) == Set(Workflow.Status.Name.allCases))
    #expect(Set(workflows.compactMap(\.status.attentionReason)) == Set(Workflow.AttentionReason.allCases))
    #expect(Set(workflows.map(\.phase)) == Set(Workflow.Phase.allCases))
    #expect(Set(workflows.map(\.kind)) == Set(Workflow.Kind.allCases + [nil]))
  }
}
