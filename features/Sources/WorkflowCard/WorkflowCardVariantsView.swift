#if DEBUG
  import Design
  import SwiftUI
  import WorkflowDatabase

  /// Cards for every phase, kind, status and attention reason, then the awkward layouts.
  public struct WorkflowCardVariantsView: View {
    let models: [WorkflowCardModel]

    public init() {
      models = Self.rows.map(WorkflowCardModel.init)
    }

    public var body: some View {
      ScrollView {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 440), spacing: 8, alignment: .top)], spacing: 8) {
          ForEach(models) { model in
            WorkflowCardView(model: model)
          }
        }
        .padding(20)
      }
      .frame(minWidth: 480, idealWidth: 1100, minHeight: 320, idealHeight: 1060)
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
    }

    static var rows: [WorkflowRow] {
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
      return phases + kinds + reasons + others
    }
  }

  #Preview {
    WorkflowCardVariantsView()
  }
#endif
