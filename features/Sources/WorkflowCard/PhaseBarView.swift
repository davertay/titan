import Design
import SwiftUI

struct PhaseBarView: View {
  let phaseBar: PhaseBar
  let color: Color

  @Environment(\.accessibilityReduceMotion)
  private var reduceMotion

  var body: some View {
    HStack(spacing: 3) {
      ForEach(phaseBar.segments.indices, id: \.self) { index in
        let segment = phaseBar.segments[index]
        let shape = RoundedRectangle(cornerRadius: 2).fill(fill(for: segment))
        if segment == .current, phaseBar.isPulsing, !reduceMotion {
          shape.phaseAnimator([1, 0.45]) { content, opacity in
            content.opacity(opacity)
          } animation: { _ in
            .easeInOut(duration: 0.7)
          }
          // Stops the pulse from also animating position changes, such as when the window resizes.
          .geometryGroup()
        } else {
          shape
        }
      }
    }
    .frame(width: 44, height: 24)
    .accessibilityElement()
    .accessibilityLabel(phaseBar.accessibilityLabel)
  }

  private func fill(for segment: PhaseBar.Segment) -> Color {
    switch segment {
    case .complete: color.mixed(0.55, over: Palette.line)
    case .current: color
    case .upcoming: Palette.line
    }
  }
}

#if DEBUG
  #Preview {
    VStack(spacing: 12) {
      PhaseBarView(phaseBar: PhaseBar(phase: .design, status: .needsYou(.question)), color: Palette.needsYou)
      PhaseBarView(phaseBar: PhaseBar(phase: .execute, status: .running), color: Palette.running)
      PhaseBarView(phaseBar: PhaseBar(phase: .pr, status: .done), color: Palette.done)
    }
    .padding()
  }
#endif
