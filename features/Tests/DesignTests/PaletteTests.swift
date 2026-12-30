import Design
import SwiftUI
import Testing

@MainActor
@Suite
struct PaletteTests {
  @Test(
    arguments: [
      (Palette.needsYou, "#1D5FD6FF", "#6EA2FFFF"),
      (Palette.running, "#D9480FFF", "#FF8A4CFF"),
      (Palette.inReview, "#7548C9FF", "#B49CFFFF"),
      (Palette.done, "#1B7A3AFF", "#5FCF84FF"),
      (Palette.parked, "#6B6F78FF", "#9A9EA8FF"),
      (Palette.link, "#0B57D0FF", "#8AB4F8FF"),
      (Palette.linkHover, "#0842A0FF", "#AECBFAFF"),
      (Palette.negative, "#C0362CFF", "#FF8A80FF"),
      (Palette.bug, "#A1201AFF", "#FFB4AEFF"),
      (Palette.feature, "#1D4FB0FF", "#A8C5FFFF"),
      (Palette.prototype, "#835C00FF", "#FFD77AFF"),
      (Palette.investigation, "#11665AFF", "#8EE0D1FF"),
    ]
  )
  func colorsAdaptToAppearance(color: Color, light: String, dark: String) {
    #expect(resolve(color, in: .light) == light)
    #expect(resolve(color, in: .dark) == dark)
  }

  @Test
  func mixesLikeCSS() {
    let color = Palette.running.mixed(0.55, over: Palette.line)
    #expect(resolve(color, in: .light) == "#DD8D6DFF")
    #expect(resolve(color, in: .dark) == "#A06141FF")
  }

  private func resolve(_ color: Color, in colorScheme: ColorScheme) -> String {
    var environment = EnvironmentValues()
    environment.colorScheme = colorScheme
    return color.resolve(in: environment).description
  }
}
