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
    ]
  )
  func statusColorsAdaptToAppearance(color: Color, light: String, dark: String) {
    #expect(resolve(color, in: .light) == light)
    #expect(resolve(color, in: .dark) == dark)
  }

  private func resolve(_ color: Color, in colorScheme: ColorScheme) -> String {
    var environment = EnvironmentValues()
    environment.colorScheme = colorScheme
    return color.resolve(in: environment).description
  }
}
