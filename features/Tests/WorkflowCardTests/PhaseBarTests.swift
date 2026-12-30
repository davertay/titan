import CustomDump
import Testing
import WorkflowDatabase

@testable import WorkflowCard

@Suite
struct PhaseBarTests {
  @Test(
    arguments: [
      (Workflow.Phase.design, [.current, .upcoming, .upcoming, .upcoming, .upcoming, .upcoming], "Design, 1 of 6"),
      (.allocate, [.complete, .current, .upcoming, .upcoming, .upcoming, .upcoming], "Allocate, 2 of 6"),
      (.execute, [.complete, .complete, .current, .upcoming, .upcoming, .upcoming], "Execute, 3 of 6"),
      (.review, [.complete, .complete, .complete, .current, .upcoming, .upcoming], "Review, 4 of 6"),
      (.try, [.complete, .complete, .complete, .complete, .current, .upcoming], "Try, 5 of 6"),
      (.pr, [.complete, .complete, .complete, .complete, .complete, .current], "PR, 6 of 6"),
    ] as [(Workflow.Phase, [PhaseBar.Segment], String)]
  )
  func marksThePhase(phase: Workflow.Phase, segments: [PhaseBar.Segment], label: String) {
    for status in [Workflow.Status.needsYou(.question), .running, .inReview, .parked] {
      let phaseBar = PhaseBar(phase: phase, status: status)
      expectNoDifference(phaseBar.segments, segments)
      #expect(phaseBar.accessibilityLabel == label)
    }
  }

  @Test(arguments: Workflow.Phase.allCases)
  func doneIsCompleteWhateverThePhase(phase: Workflow.Phase) {
    let phaseBar = PhaseBar(phase: phase, status: .done)
    expectNoDifference(phaseBar.segments, Array(repeating: .complete, count: 6))
    #expect(phaseBar.accessibilityLabel == "Done, all 6 phases complete")
  }

  @Test(
    arguments: [
      (Workflow.Status.needsYou(.fault), false),
      (.running, true),
      (.inReview, false),
      (.done, false),
      (.parked, false),
    ]
  )
  func onlyRunningPulses(status: Workflow.Status, isPulsing: Bool) {
    #expect(PhaseBar(phase: .execute, status: status).isPulsing == isPulsing)
  }
}
