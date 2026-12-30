import Design
import SwiftUI

struct NowLineView: View {
  let nowLine: NowLine
  let color: Color

  var body: some View {
    HStack(alignment: .firstTextBaseline, spacing: 8) {
      Image(systemName: nowLine.icon.systemName)
        .font(.system(size: 12.5, weight: .medium))
        .foregroundStyle(color)
        .frame(width: 14)
        .accessibilityHidden(true)
      Text("\(Text(nowLine.emphasis).fontWeight(.semibold).foregroundStyle(color))\(nowLine.remainder)")
        .font(.system(size: 14))
        .lineSpacing(3)
    }
  }
}

#if DEBUG
  #Preview {
    VStack(alignment: .leading, spacing: 12) {
      NowLineView(
        nowLine: NowLine(
          text: "Design question: should a retry reuse the failed Session?",
          status: .needsYou(.question)
        ),
        color: Palette.needsYou
      )
      NowLineView(nowLine: NowLine(text: "Merged as PR #273", status: .done), color: Palette.done)
    }
    .padding()
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }
#endif
