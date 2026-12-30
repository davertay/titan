import Testing
import WorkflowDatabase

@testable import WorkflowCard

@Suite
struct NowLineTests {
  @Test(
    arguments: [
      (.needsYou(.question), .question),
      (.needsYou(.flaggedReview), .flaggedReview),
      (.needsYou(.parkedDiscovery), .parkedDiscovery),
      (.needsYou(.fault), .fault),
      (.needsYou(.readyToTry), .readyToTry),
      (.running, .activity),
      (.inReview, .pullRequest),
      (.done, .checkmark),
      (.parked, .pause),
    ] as [(Workflow.Status, NowLine.Icon)]
  )
  func iconFollowsTheStatus(status: Workflow.Status, icon: NowLine.Icon) {
    #expect(NowLine(text: "", status: status).icon == icon)
  }

  @Test
  func everyIconHasItsOwnSymbol() {
    let symbols = Set(NowLine.Icon.allCases.map(\.systemName))
    #expect(symbols.count == NowLine.Icon.allCases.count)
  }

  @Test(
    arguments: [
      ("Design question: reuse it?", "Design question:", " reuse it?"),
      ("PR #96: failing: visual diff", "PR #96:", " failing: visual diff"),
      ("Merged as PR #273", "", "Merged as PR #273"),
      (": nothing before", "", ": nothing before"),
      ("", "", ""),
    ]
  )
  func emphasizesTextBeforeTheFirstColon(text: String, emphasis: String, remainder: String) {
    let nowLine = NowLine(text: text, status: .running)
    #expect(nowLine.emphasis == emphasis)
    #expect(nowLine.remainder == remainder)
  }
}
