import Design
import SwiftUI
import WorkflowDatabase

struct WorkflowMetricsView: View {
  let metrics: WorkflowMetrics
  let color: Color
  let onPullRequestLinkTapped: () -> Void

  var body: some View {
    Grid(alignment: .leading, horizontalSpacing: 14, verticalSpacing: 10) {
      GridRow {
        updated.frame(width: 76, alignment: .leading)
        issueProgress.frame(width: 80, alignment: .leading)
        agentTime.frame(width: 80, alignment: .leading)
        linesChanged.frame(width: 104, alignment: .leading)
      }
      GridRow {
        spend
        turns
        host
        pullRequest
      }
    }
    .font(.system(size: 14, weight: .semibold).monospacedDigit())
    .lineLimit(1)
    .minimumScaleFactor(0.7)
    .fixedSize()
    .padding(.leading, 17)
    .overlay(alignment: .leading) {
      Rectangle()
        .fill(color.mixed(0.18, over: Palette.line))
        .frame(width: 1)
    }
  }

  private var updated: some View {
    cell(metrics.updated.accessibilityLabel) {
      soft(metrics.updated.text)
    }
  }

  private var issueProgress: some View {
    cell(metrics.issueProgress.accessibilityLabel) {
      if let fraction = metrics.issueProgress.fraction {
        Text(metrics.issueProgress.text)
        ProgressBarView(fraction: fraction, color: color)
      } else {
        soft(metrics.issueProgress.text)
      }
    }
  }

  @ViewBuilder
  private var agentTime: some View {
    if let agentTime = metrics.agentTime {
      cell(agentTime.accessibilityLabel) {
        icon("clock")
        Text(agentTime.text)
      }
    } else {
      blank
    }
  }

  @ViewBuilder
  private var linesChanged: some View {
    if let linesChanged = metrics.linesChanged {
      cell(linesChanged.accessibilityLabel) {
        let added = Text(linesChanged.added).foregroundStyle(Palette.done)
        let removed = Text(linesChanged.removed).foregroundStyle(Palette.negative)
        Text("\(added) \(removed)")
      }
    } else {
      blank
    }
  }

  private var spend: some View {
    cell(metrics.spend.accessibilityLabel) {
      Text(metrics.spend.text)
    }
  }

  private var turns: some View {
    cell(metrics.turns.accessibilityLabel) {
      icon("bubble.left")
      Text(metrics.turns.text)
    }
  }

  private var host: some View {
    cell(metrics.host.accessibilityLabel) {
      soft(metrics.host.text)
    }
  }

  @ViewBuilder
  private var pullRequest: some View {
    if let pullRequest = metrics.pullRequest {
      PullRequestLinkView(pullRequest: pullRequest, onTapped: onPullRequestLinkTapped)
    } else {
      blank
    }
  }

  private var blank: some View {
    Color.clear
      .frame(height: 0)
      .accessibilityHidden(true)
  }

  private func soft(_ text: String) -> some View {
    Text(text)
      .fontWeight(.medium)
      .foregroundStyle(Palette.mute)
  }

  private func icon(_ systemName: String) -> some View {
    Image(systemName: systemName)
      .font(.system(size: 12, weight: .medium))
      .foregroundStyle(Palette.mute)
  }

  private func cell(_ label: String, @ViewBuilder content: () -> some View) -> some View {
    HStack(spacing: 5, content: content)
      .help(label)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(label)
  }
}

#if DEBUG
  #Preview("All metrics") {
    let row = WorkflowRow.preview(pullRequest: Workflow.PullRequest(number: 418, checks: .passed))
    WorkflowMetricsView(
      metrics: WorkflowMetrics(workflow: row.workflow, now: WorkflowRow.previewNow),
      color: Palette.inReview
    ) {}
    .padding()
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }

  #Preview("Checks failing, dark") {
    let row = WorkflowRow.preview(pullRequest: Workflow.PullRequest(number: 96, checks: .failing))
    WorkflowMetricsView(
      metrics: WorkflowMetrics(workflow: row.workflow, now: WorkflowRow.previewNow),
      color: Palette.inReview
    ) {}
    .padding()
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
    .preferredColorScheme(.dark)
  }

  #Preview("Missing metrics") {
    let row = WorkflowRow.preview(issueProgress: nil, linesChanged: nil, agentSeconds: nil)
    WorkflowMetricsView(
      metrics: WorkflowMetrics(workflow: row.workflow, now: WorkflowRow.previewNow),
      color: Palette.running
    ) {}
    .padding()
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }

  #Preview("Large diff") {
    let lines = Workflow.LinesChanged(added: 12384, removed: 9650)
    let row = WorkflowRow.preview(issueProgress: nil, linesChanged: lines, agentSeconds: nil)
    WorkflowMetricsView(
      metrics: WorkflowMetrics(workflow: row.workflow, now: WorkflowRow.previewNow),
      color: Palette.running
    ) {}
    .padding()
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }
#endif
