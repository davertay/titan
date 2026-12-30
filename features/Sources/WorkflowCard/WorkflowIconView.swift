import Design
import SwiftUI

struct WorkflowIconView: View {
  let emoji: String
  let phaseBar: PhaseBar
  let color: Color

  private let tile = RoundedRectangle(cornerRadius: 12, style: .circular)

  var body: some View {
    VStack(spacing: 5) {
      Text(emoji)
        .font(.system(size: 30))
        .frame(width: 48, height: 48)
        .background(Palette.panel, in: tile)
        .overlay {
          tile.strokeBorder(color.mixed(0.22, over: Palette.line))
        }
        .accessibilityHidden(true)
      PhaseBarView(phaseBar: phaseBar, color: color)
    }
  }
}

#if DEBUG
  #Preview("Running") {
    WorkflowIconView(emoji: "🐝", phaseBar: PhaseBar(phase: .execute, status: .running), color: Palette.running)
      .padding()
      .background(Palette.background)
  }

  #Preview("Parked, dark") {
    WorkflowIconView(emoji: "🪁", phaseBar: PhaseBar(phase: .review, status: .parked), color: Palette.parked)
      .padding()
      .background(Palette.background)
      .preferredColorScheme(.dark)
  }

  #Preview("Done") {
    WorkflowIconView(emoji: "🚀", phaseBar: PhaseBar(phase: .pr, status: .done), color: Palette.done)
      .padding()
      .background(Palette.background)
  }
#endif
