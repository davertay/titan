#if DEBUG
  import Dependencies
  import Design
  import SwiftUI
  import WorkflowDatabase

  /// Cards for every mix of metrics, phase, kind, status and attention reason, then the awkward layouts.
  public struct WorkflowCardVariantsView: View {
    let models: [WorkflowCardModel]

    public init() {
      models = withDependencies {
        $0.date.now = WorkflowRow.previewNow
      } operation: {
        Self.rows.map { WorkflowCardModel(row: $0) }
      }
    }

    public var body: some View {
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 820), spacing: 8, alignment: .top)], spacing: 8) {
          ForEach(models) { model in
            WorkflowCardView(model: model)
          }
        }
        .padding(20)
      }
      .frame(
        minWidth: WorkflowCardView.minimumContainerWidth,
        idealWidth: 1720,
        minHeight: 320,
        idealHeight: 1060
      )
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
    }

    static var rows: [WorkflowRow] {
      let checks = Workflow.PullRequest.Checks.allCases.enumerated()
        .map { index, checks in
          WorkflowRow.preview(
            number: index + 41,
            title: "All metrics, checks \(checks.rawValue)",
            status: .inReview,
            phase: .pr,
            nowLine: "PR #418 open",
            pullRequest: Workflow.PullRequest(number: 418, checks: checks)
          )
        }
      let metrics: [WorkflowRow] = [
        .preview(
          number: 44,
          title: "Wide metrics",
          issueProgress: Workflow.IssueProgress(completed: 12, total: 48),
          linesChanged: Workflow.LinesChanged(added: 12_040, removed: 11_800),
          agentSeconds: 27 * 60 * 60 + 5 * 60,
          pullRequest: Workflow.PullRequest(number: 12_345, checks: .running)
        ),
        .preview(number: 45, title: "Only agent time", issueProgress: nil, linesChanged: nil),
        .preview(number: 46, title: "Only lines changed", issueProgress: nil, agentSeconds: nil),
        .preview(
          number: 47,
          title: "Only a pull request",
          issueProgress: nil,
          linesChanged: nil,
          agentSeconds: nil,
          pullRequest: Workflow.PullRequest(number: 418, checks: .passed)
        ),
        .preview(
          number: 48,
          title: "Missing metrics",
          issueProgress: nil,
          linesChanged: nil,
          agentSeconds: nil
        ),
      ]
      let phases = Workflow.Phase.allCases.enumerated()
        .map { index, phase in
          WorkflowRow.preview(number: index + 1, title: "Running, \(phase.rawValue)", phase: phase)
        }
      let kinds = Workflow.Kind.allCases.enumerated()
        .map { index, kind in
          WorkflowRow.preview(number: index + 11, title: "Kind, \(kind.rawValue)", kind: kind)
        }
      let reasons = Workflow.AttentionReason.allCases.enumerated()
        .map { index, reason in
          WorkflowRow.preview(
            number: index + 21,
            title: "Needs You, \(reason.rawValue)",
            status: .needsYou(reason),
            phase: .design,
            nowLine: "Attention reason: \(reason.rawValue)"
          )
        }
      let others: [WorkflowRow] = [
        .preview(
          number: 31,
          title: "In Review",
          status: .inReview,
          phase: .pr,
          nowLine: "PR #418 open, checks passed, 1 approval"
        ),
        .preview(number: 32, title: "Done", status: .done, phase: .pr, nowLine: "Merged as PR #273"),
        .preview(
          number: 33,
          title: "Parked",
          status: .parked,
          phase: .review,
          nowLine: "Set aside: overlaps with the Brief work"
        ),
        .preview(number: 34, title: "No kind or labels", kind: nil, labels: []),
        .preview(
          number: 1234,
          title: "A long title that keeps going well past the end of the first line to show how the card wraps",
          status: .needsYou(.parkedDiscovery),
          nowLine:
            "Parked discovery: conflict rule for edits made on two devices isn't in the Design. New Design session opened.",
          labels: ["sync", "ios", "reliability", "billing", "security", "perf", "agent"]
        ),
      ]
      return checks + metrics + phases + kinds + reasons + others
    }
  }

  #Preview {
    WorkflowCardVariantsView()
  }
#endif
