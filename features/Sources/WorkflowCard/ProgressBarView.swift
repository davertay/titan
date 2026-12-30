import Design
import SwiftUI

struct ProgressBarView: View {
  /// From 0 to 1.
  let fraction: Double
  let color: Color

  private let width: CGFloat = 28

  var body: some View {
    Palette.line
      .overlay(alignment: .leading) {
        color.frame(width: width * fraction)
      }
      .frame(width: width, height: 5)
      .clipShape(.rect(cornerRadius: 3))
  }
}

#if DEBUG
  #Preview {
    VStack(spacing: 12) {
      ProgressBarView(fraction: 0, color: Palette.running)
      ProgressBarView(fraction: 0.4, color: Palette.running)
      ProgressBarView(fraction: 1, color: Palette.done)
    }
    .padding()
  }
#endif
