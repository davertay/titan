import Dependencies
import Design
import SwiftUI

public struct WorkflowCardView: View {
  /// The narrowest container that fits a full card and its margins.
  /// Depends on the column widths in `WorkflowMetricsView`.
  public static let minimumContainerWidth: CGFloat = 880

  let model: WorkflowCardModel

  @Environment(\.openWindow)
  private var openWindow
  @State
  private var isHovered = false

  private let shape = RoundedRectangle(cornerRadius: 12, style: .circular)

  public init(model: WorkflowCardModel) {
    self.model = model
  }

  public var body: some View {
    Button {
      model.cardTapped { openWindow(value: $0) }
    } label: {
      HStack(spacing: 14) {
        HStack(alignment: .top, spacing: 14) {
          WorkflowIconView(emoji: model.emoji, phaseBar: model.phaseBar, color: model.statusColor)
          WorkflowDetailsView(
            title: model.title,
            number: model.number,
            nowLine: model.nowLine,
            kind: model.kind,
            labels: model.labels,
            repoName: model.repoName,
            color: model.statusColor
          )
        }
        TimelineView(.everyMinute) { _ in
          WorkflowMetricsView(metrics: model.metrics, color: model.statusColor) {
            model.pullRequestLinkTapped()
          }
        }
      }
      .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 16))
      .background(model.statusColor.mixed(model.tint, over: Palette.panel), in: shape)
      .overlay {
        shape.strokeBorder(borderColor, style: StrokeStyle(lineWidth: 1, dash: model.hasDashedBorder ? [3, 3] : []))
      }
      .contentShape([.interaction, .focusEffect], shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }

  private var borderColor: Color {
    isHovered ? model.statusColor : model.statusColor.mixed(0.26, over: Palette.line)
  }
}

#if DEBUG
  #Preview("Running") {
    let _ = prepareDependencies { $0.date.now = WorkflowRow.previewNow }
    WorkflowCardView(model: WorkflowCardModel(row: .preview()))
      .padding()
      .frame(width: WorkflowCardView.minimumContainerWidth)
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
  }

  #Preview("Parked, dark") {
    let _ = prepareDependencies { $0.date.now = WorkflowRow.previewNow }
    WorkflowCardView(model: WorkflowCardModel(row: .preview(status: .parked)))
      .padding()
      .frame(width: WorkflowCardView.minimumContainerWidth)
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
      .preferredColorScheme(.dark)
  }
#endif
