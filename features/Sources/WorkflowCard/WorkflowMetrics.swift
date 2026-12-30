import Foundation
import WorkflowDatabase

/// A workflow's metrics, formatted for display. Optional metrics are nil when there is nothing to show.
struct WorkflowMetrics: Equatable {
  struct Metric: Equatable {
    let text: String
    let accessibilityLabel: String
  }

  struct IssueProgress: Equatable {
    let text: String
    /// From 0 to 1, or nil if there are no issues yet.
    let fraction: Double?
    let accessibilityLabel: String
  }

  struct LinesChanged: Equatable {
    let added: String
    let removed: String
    let accessibilityLabel: String
  }

  struct PullRequest: Equatable {
    let number: String
    let checks: Workflow.PullRequest.Checks
    let accessibilityLabel: String
    let linkAccessibilityLabel: String
  }

  let updated: Metric
  let issueProgress: IssueProgress
  let agentTime: Metric?
  let linesChanged: LinesChanged?
  let spend: Metric
  let turns: Metric
  let host: Metric
  let pullRequest: PullRequest?

  init(workflow: Workflow, now: Date) {
    updated = Metric(updatedAt: workflow.updatedAt, now: now)
    issueProgress = IssueProgress(workflow.issueProgress)
    agentTime = workflow.agentSeconds.map(Metric.init(agentSeconds:))
    linesChanged = workflow.linesChanged.map(LinesChanged.init)
    let dollars = workflow.spend.formatted(.currency(code: "USD").locale(english))
    spend = Metric(text: dollars, accessibilityLabel: "Spend \(dollars)")
    turns = Metric(text: "\(workflow.turns)", accessibilityLabel: count(workflow.turns, "turn"))
    host = Metric(text: workflow.host, accessibilityLabel: "Host \(workflow.host)")
    pullRequest = workflow.pullRequest.map(PullRequest.init)
  }
}

extension WorkflowMetrics.Metric {
  fileprivate init(updatedAt: Date, now: Date) {
    let minutes = Int(now.timeIntervalSince(updatedAt) / 60)
    let hours = minutes / 60
    let days = hours / 24
    if minutes < 1 {
      self.init(text: "just now", accessibilityLabel: "Updated just now")
    } else if hours < 1 {
      self.init(text: "\(minutes)m ago", accessibilityLabel: "Updated \(count(minutes, "minute")) ago")
    } else if days < 1 {
      self.init(text: "\(hours)h ago", accessibilityLabel: "Updated \(count(hours, "hour")) ago")
    } else {
      self.init(text: "\(days)d ago", accessibilityLabel: "Updated \(count(days, "day")) ago")
    }
  }

  fileprivate init(agentSeconds: Int) {
    let (hours, minutes) = (agentSeconds / 60).quotientAndRemainder(dividingBy: 60)
    if hours < 1 {
      self.init(text: "\(minutes)m", accessibilityLabel: "Agent time \(count(minutes, "minute"))")
    } else {
      self.init(
        text: "\(hours)h \(minutes < 10 ? "0" : "")\(minutes)m",
        accessibilityLabel: "Agent time \(count(hours, "hour")), \(count(minutes, "minute"))"
      )
    }
  }
}

extension WorkflowMetrics.IssueProgress {
  fileprivate init(_ progress: Workflow.IssueProgress?) {
    guard let progress else {
      self.init(text: "—", fraction: nil, accessibilityLabel: "No issues yet")
      return
    }
    self.init(
      text: "\(progress.completed)/\(progress.total)",
      fraction: progress.total > 0 ? min(max(Double(progress.completed) / Double(progress.total), 0), 1) : 0,
      accessibilityLabel: "\(progress.completed) of \(count(progress.total, "issue")) complete"
    )
  }
}

extension WorkflowMetrics.LinesChanged {
  fileprivate init(_ lines: Workflow.LinesChanged) {
    self.init(
      added: "+\(compactLines(lines.added))",
      removed: "−\(compactLines(lines.removed))",
      accessibilityLabel: "\(count(lines.added, "line")) added, \(lines.removed) removed"
    )
  }
}

extension WorkflowMetrics.PullRequest {
  fileprivate init(_ pullRequest: Workflow.PullRequest) {
    self.init(
      number: "#\(pullRequest.number)",
      checks: pullRequest.checks,
      accessibilityLabel: "Pull request \(pullRequest.number), checks \(pullRequest.checks.title)",
      linkAccessibilityLabel: "Open pull request \(pullRequest.number)"
    )
  }
}

extension Workflow.PullRequest.Checks {
  fileprivate var title: String {
    switch self {
    case .passed: "passed"
    case .failing: "failing"
    case .running: "running"
    }
  }
}

private let english = Locale(identifier: "en_US")

/// Abbreviates large line counts (12,040 becomes 12K) so they fit the metrics column.
private func compactLines(_ value: Int) -> String {
  value < 10_000 ? "\(value)" : value.formatted(.number.notation(.compactName).locale(english))
}

private func count(_ value: Int, _ noun: String) -> String {
  "\(value) \(noun)\(value == 1 ? "" : "s")"
}
