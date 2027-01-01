import SwiftUI

public struct ChipView: View {
  private let text: String
  private let weight: Font.Weight
  private let color: Color
  private let background: Color

  public init(
    text: String,
    weight: Font.Weight = .regular,
    color: Color = Palette.ink,
    background: Color = Palette.chip
  ) {
    self.text = text
    self.weight = weight
    self.color = color
    self.background = background
  }

  public var body: some View {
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
