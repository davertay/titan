import CustomDump
import Dependencies
import DependenciesTestSupport
import Foundation
import Testing
import WorkflowDatabase

@testable import WorkflowCard

private let now = Date(timeIntervalSince1970: 1_234_567_890)

@MainActor
@Suite(.dependencies { $0.date.now = now })
struct WorkflowMetricsTests {
  @Test
  func formatsEveryMetric() {
    let model = WorkflowCardModel(
      row: row {
        $0.issueProgress = Workflow.IssueProgress(completed: 3, total: 7)
        $0.linesChanged = Workflow.LinesChanged(added: 1204, removed: 1180)
        $0.agentSeconds = 192 * 60
        $0.pullRequest = Workflow.PullRequest(number: 418, checks: .failing)
      }
    )
    let metrics = model.metrics
    expectNoDifference(metrics.updated, Metric(text: "5m ago", accessibilityLabel: "Updated 5 minutes ago"))
    expectNoDifference(
      metrics.issueProgress,
      WorkflowMetrics.IssueProgress(text: "3/7", fraction: 3 / 7, accessibilityLabel: "3 of 7 issues complete")
    )
    expectNoDifference(
      metrics.agentTime,
      Metric(text: "3h 12m", accessibilityLabel: "Agent time 3 hours, 12 minutes")
    )
    expectNoDifference(
      metrics.linesChanged,
      WorkflowMetrics.LinesChanged(
        added: "+1204",
        removed: "−1180",
        accessibilityLabel: "1204 lines added, 1180 removed"
      )
    )
    expectNoDifference(metrics.spend, Metric(text: "$11.80", accessibilityLabel: "Spend $11.80"))
    expectNoDifference(metrics.turns, Metric(text: "72", accessibilityLabel: "72 turns"))
    expectNoDifference(metrics.host, Metric(text: "Sprite", accessibilityLabel: "Host Sprite"))
    expectNoDifference(
      metrics.pullRequest,
      WorkflowMetrics.PullRequest(
        number: "#418",
        checks: .failing,
        accessibilityLabel: "Pull request 418, checks failing",
        linkAccessibilityLabel: "Open pull request 418"
      )
    )
  }

  @Test(
    arguments: [
      (9_999, "+9999"),
      (10_000, "+10K"),
      (123_456, "+123K"),
      (1_234_567, "+1.2M"),
    ]
  )
  func largeLineCountsAreCompact(added: Int, text: String) {
    let metrics = WorkflowCardModel(row: row { $0.linesChanged = Workflow.LinesChanged(added: added, removed: 0) }).metrics
    #expect(metrics.linesChanged?.added == text)
  }

  @Test
  func missingIssueProgressShowsADashAndOthersAreBlank() {
    let metrics = WorkflowCardModel(row: row()).metrics
    expectNoDifference(
      metrics.issueProgress,
      WorkflowMetrics.IssueProgress(text: "—", fraction: nil, accessibilityLabel: "No issues yet")
    )
    #expect(metrics.agentTime == nil)
    #expect(metrics.linesChanged == nil)
    #expect(metrics.pullRequest == nil)
  }

  @Test(
    arguments: [
      (-30, "just now", "Updated just now"),
      (0, "just now", "Updated just now"),
      (59, "just now", "Updated just now"),
      (60, "1m ago", "Updated 1 minute ago"),
      (3599, "59m ago", "Updated 59 minutes ago"),
      (3600, "1h ago", "Updated 1 hour ago"),
      (86_399, "23h ago", "Updated 23 hours ago"),
      (86_400, "1d ago", "Updated 1 day ago"),
      (100 * 86_400, "100d ago", "Updated 100 days ago"),
    ] as [(TimeInterval, String, String)]
  )
  func updatedIsRelativeToNow(secondsAgo: TimeInterval, text: String, accessibilityLabel: String) {
    let model = WorkflowCardModel(row: row { $0.updatedAt = now.addingTimeInterval(-secondsAgo) })
    expectNoDifference(model.metrics.updated, Metric(text: text, accessibilityLabel: accessibilityLabel))
  }

  @Test
  func updatedFollowsTheCurrentDate() {
    let currentDate = LockIsolated(now)
    withDependencies {
      $0.date = DateGenerator { currentDate.value }
    } operation: {
      let model = WorkflowCardModel(row: row())
      #expect(model.metrics.updated.text == "5m ago")
      currentDate.setValue(now.addingTimeInterval(60))
      #expect(model.metrics.updated.text == "6m ago")
    }
  }

  @Test(
    arguments: [
      (0, "0m", "Agent time 0 minutes"),
      (38 * 60 + 59, "38m", "Agent time 38 minutes"),
      (60 * 60, "1h 00m", "Agent time 1 hour, 0 minutes"),
      (125 * 60, "2h 05m", "Agent time 2 hours, 5 minutes"),
      (27 * 60 * 60, "27h 00m", "Agent time 27 hours, 0 minutes"),
    ] as [(Int, String, String)]
  )
  func agentTime(seconds: Int, text: String, accessibilityLabel: String) {
    let model = WorkflowCardModel(row: row { $0.agentSeconds = seconds })
    expectNoDifference(model.metrics.agentTime, Metric(text: text, accessibilityLabel: accessibilityLabel))
  }

  @Test(arguments: [(0, "$0.00"), (0.4, "$0.40"), (5.6, "$5.60"), (1234.5, "$1,234.50")])
  func spendHasTwoDecimals(spend: Double, text: String) {
    #expect(WorkflowCardModel(row: row { $0.spend = spend }).metrics.spend.text == text)
  }

  @Test(arguments: [(0, 0, 0), (0, 4, 0), (1, 4, 0.25), (4, 4, 1), (5, 4, 1)])
  func issueFractionStaysInRange(completed: Int, total: Int, fraction: Double) {
    let model = WorkflowCardModel(
      row: row { $0.issueProgress = Workflow.IssueProgress(completed: completed, total: total) }
    )
    #expect(model.metrics.issueProgress.fraction == fraction)
  }

  @Test(
    arguments: [
      (.passed, "Pull request 418, checks passed"),
      (.failing, "Pull request 418, checks failing"),
      (.running, "Pull request 418, checks running"),
    ] as [(Workflow.PullRequest.Checks, String)]
  )
  func pullRequestLabelDescribesChecks(checks: Workflow.PullRequest.Checks, accessibilityLabel: String) {
    let model = WorkflowCardModel(row: row { $0.pullRequest = Workflow.PullRequest(number: 418, checks: checks) })
    #expect(model.metrics.pullRequest?.accessibilityLabel == accessibilityLabel)
  }

  @Test
  func singularNouns() {
    let metrics = WorkflowCardModel(
      row: row {
        $0.turns = 1
        $0.issueProgress = Workflow.IssueProgress(completed: 1, total: 1)
        $0.linesChanged = Workflow.LinesChanged(added: 1, removed: 0)
      }
    )
    .metrics
    #expect(metrics.turns.accessibilityLabel == "1 turn")
    #expect(metrics.issueProgress.accessibilityLabel == "1 of 1 issue complete")
    #expect(metrics.linesChanged?.accessibilityLabel == "1 line added, 0 removed")
  }

  @Test
  func variantsCoverFullPartialAndMissingMetrics() {
    let workflows = WorkflowCardVariantsView.rows.map(\.workflow)
    let presentCounts = workflows.map { workflow in
      [
        workflow.issueProgress != nil, workflow.linesChanged != nil, workflow.agentSeconds != nil,
        workflow.pullRequest != nil,
      ]
      .count { $0 }
    }
    #expect(Set(presentCounts).isSuperset(of: [0, 1, 4]))
    #expect(Set(workflows.compactMap(\.pullRequest?.checks)) == Set(Workflow.PullRequest.Checks.allCases))
  }
}

private typealias Metric = WorkflowMetrics.Metric

private func row(_ update: (inout Workflow) -> Void = { _ in }) -> WorkflowRow {
  var row = WorkflowRow.preview(issueProgress: nil, linesChanged: nil, agentSeconds: nil, pullRequest: nil)
  row.workflow.spend = 11.8
  row.workflow.turns = 72
  row.workflow.host = "Sprite"
  row.workflow.updatedAt = now.addingTimeInterval(-5 * 60)
  update(&row.workflow)
  return row
}
