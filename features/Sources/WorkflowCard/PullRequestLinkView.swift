import Design
import SwiftUI
import WorkflowDatabase

struct PullRequestLinkView: View {
  let pullRequest: WorkflowMetrics.PullRequest
  let onTapped: () -> Void

  @State
  private var isHovered = false

  var body: some View {
    HStack(spacing: 5) {
      Image(systemName: pullRequest.checks.systemName)
        .font(.system(size: 12, weight: .medium))
        .foregroundStyle(pullRequest.checks.color)
        .accessibilityLabel(pullRequest.accessibilityLabel)
      Button(action: onTapped) {
        Text(pullRequest.number)
          .underline()
          .foregroundStyle(isHovered ? Palette.linkHover : Palette.link)
          .contentShape(.rect)
      }
      .buttonStyle(.plain)
      .pointerStyle(.link)
      .onHover { isHovered = $0 }
      .accessibilityLabel(pullRequest.linkAccessibilityLabel)
    }
    .help(pullRequest.accessibilityLabel)
  }
}

extension Workflow.PullRequest.Checks {
  fileprivate var systemName: String {
    switch self {
    case .passed: "checkmark"
    case .failing: "exclamationmark.triangle"
    case .running: "clock"
    }
  }

  fileprivate var color: Color {
    switch self {
    case .passed: Palette.done
    case .failing: Palette.negative
    case .running: Palette.needsYou
    }
  }
}

#if DEBUG
  #Preview {
    VStack(alignment: .leading, spacing: 12) {
      ForEach(Workflow.PullRequest.Checks.allCases, id: \.self) { checks in
        let row = WorkflowRow.preview(pullRequest: Workflow.PullRequest(number: 418, checks: checks))
        if let pullRequest = WorkflowMetrics(workflow: row.workflow, now: WorkflowRow.previewNow).pullRequest {
          PullRequestLinkView(pullRequest: pullRequest) {}
        }
      }
    }
    .padding()
    .background(Palette.panel)
  }
#endif
