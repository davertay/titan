import Design
import SwiftUI

struct ChipView: View {
  let text: String
  var weight = Font.Weight.regular
  var color = Palette.ink
  var background = Palette.chip

  var body: some View {
    Text(text)
      .font(.system(size: 12.5, weight: weight))
      .lineLimit(1)
      .foregroundStyle(color)
      .padding(.horizontal, 8)
      .frame(height: 23)
      .background(background, in: RoundedRectangle(cornerRadius: 6, style: .circular))
  }
}

#if DEBUG
  #Preview {
    HStack {
      ChipView(text: "bug", weight: .semibold, color: Palette.bug, background: Palette.bugChip)
      ChipView(text: "billing")
    }
    .padding()
    .background(Palette.panel)
  }
#endif
