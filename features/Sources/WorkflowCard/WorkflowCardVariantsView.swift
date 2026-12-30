#if DEBUG
  import Design
  import SwiftUI
  import WorkflowDatabase

  /// Running cards in every phase, then a card for each other status.
  public struct WorkflowCardVariantsView: View {
    let models: [WorkflowCardModel]

    public init() {
      models = Self.rows.map(WorkflowCardModel.init)
    }

    public var body: some View {
      ScrollView {
        VStack(alignment: .leading, spacing: 8) {
          ForEach(models) { model in
            WorkflowCardView(model: model)
          }
        }
        .padding(20)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .frame(minWidth: 480, idealWidth: 900, minHeight: 320, idealHeight: 890)
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
    }

    static var rows: [WorkflowRow] {
      let running = Workflow.Phase.allCases.map { (Workflow.Status.running, $0) }
      let others: [(Workflow.Status, Workflow.Phase)] = [
        (.needsYou(.question), .design),
        (.inReview, .pr),
        (.done, .pr),
        (.parked, .review),
      ]
      return (running + others).enumerated()
        .map { index, variant in
          let (status, phase) = variant
          return .preview(
            number: index + 1,
            title: "\(status.name.rawValue), \(phase.rawValue)",
            status: status,
            phase: phase
          )
        }
    }
  }

  #Preview {
    WorkflowCardVariantsView()
  }
#endif
