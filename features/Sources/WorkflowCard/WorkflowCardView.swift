import Design
import SwiftUI

public struct WorkflowCardView: View {
  let model: WorkflowCardModel

  public init(model: WorkflowCardModel) {
    self.model = model
  }

  public var body: some View {
    HStack(alignment: .top, spacing: 14) {
      WorkflowIconView(emoji: model.emoji, phaseBar: model.phaseBar, color: model.statusColor)
      HStack(spacing: 8) {
        Text(model.title)
          .font(.system(size: 15.5, weight: .semibold))
        Text(model.number)
          .font(.system(size: 13).monospacedDigit())
          .foregroundStyle(Palette.mute)
      }
    }
    .accessibilityElement(children: .combine)
  }
}

#if DEBUG
  #Preview {
    WorkflowCardView(model: WorkflowCardModel(row: .preview()))
      .padding()
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
  }
#endif
