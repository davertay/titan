import SwiftUI

/// Shared colors that adapt to light and dark appearance.
public enum Palette {
  public static let background = Color(light: 0xF3F3F1, dark: 0x111214)
  public static let panel = Color(light: 0xFFFFFF, dark: 0x1A1B1F)
  public static let ink = Color(light: 0x17181C, dark: 0xECECEE)
  public static let mute = Color(light: 0x5D6068, dark: 0xA1A4AD)
  public static let line = Color(light: 0xE2E2DF, dark: 0x2C2E34)
  public static let chip = Color(light: 0xF0F0EE, dark: 0x25272C)

  public static let needsYou = Color(light: 0x1D5FD6, dark: 0x6EA2FF)
  public static let running = Color(light: 0xD9480F, dark: 0xFF8A4C)
  public static let inReview = Color(light: 0x7548C9, dark: 0xB49CFF)
  public static let done = Color(light: 0x1B7A3A, dark: 0x5FCF84)
  public static let parked = Color(light: 0x6B6F78, dark: 0x9A9EA8)

  public static let link = Color(light: 0x0B57D0, dark: 0x8AB4F8)
  public static let linkHover = Color(light: 0x0842A0, dark: 0xAECBFA)
  public static let negative = Color(light: 0xC0362C, dark: 0xFF8A80)

  public static let bug = Color(light: 0xA1201A, dark: 0xFFB4AE)
  public static let bugChip = Color(light: 0xFDE2E1, dark: 0x4A1F1E)
  public static let feature = Color(light: 0x1D4FB0, dark: 0xA8C5FF)
  public static let featureChip = Color(light: 0xDFEAFE, dark: 0x1D2C4A)
  public static let prototype = Color(light: 0x835C00, dark: 0xFFD77A)
  public static let prototypeChip = Color(light: 0xFDF0CF, dark: 0x43361A)
  public static let investigation = Color(light: 0x11665A, dark: 0x8EE0D1)
  public static let investigationChip = Color(light: 0xE3F4F1, dark: 0x173D38)
}

extension Color {
  /// Mixes `fraction` of this color with the rest of `base`, like CSS `color-mix(in srgb, …)`.
  public func mixed(_ fraction: Double, over base: Color) -> Color {
    base.mix(with: self, by: fraction, in: .device)
  }

  fileprivate init(light: UInt32, dark: UInt32) {
    self.init(
      nsColor: NSColor(name: nil) { appearance in
        let isDark = appearance.bestMatch(from: [.aqua, .darkAqua]) == .darkAqua
        return NSColor(hex: isDark ? dark : light)
      }
    )
  }
}

extension NSColor {
  fileprivate convenience init(hex: UInt32) {
    self.init(
      srgbRed: CGFloat(hex >> 16 & 0xFF) / 255,
      green: CGFloat(hex >> 8 & 0xFF) / 255,
      blue: CGFloat(hex & 0xFF) / 255,
      alpha: 1
    )
  }
}

#if DEBUG
  private struct PaletteSwatches: View {
    private let groups: [(String, [(String, Color)])] = [
      (
        "Surfaces",
        [
          ("background", Palette.background), ("panel", Palette.panel), ("ink", Palette.ink),
          ("mute", Palette.mute), ("line", Palette.line), ("chip", Palette.chip),
        ]
      ),
      (
        "Status",
        [
          ("needsYou", Palette.needsYou), ("running", Palette.running), ("inReview", Palette.inReview),
          ("done", Palette.done), ("parked", Palette.parked),
        ]
      ),
      (
        "Text",
        [("link", Palette.link), ("linkHover", Palette.linkHover), ("negative", Palette.negative)]
      ),
      (
        "Kinds",
        [
          ("bug", Palette.bug), ("bugChip", Palette.bugChip),
          ("feature", Palette.feature), ("featureChip", Palette.featureChip),
          ("prototype", Palette.prototype), ("prototypeChip", Palette.prototypeChip),
          ("investigation", Palette.investigation), ("investigationChip", Palette.investigationChip),
        ]
      ),
    ]

    var body: some View {
      VStack(alignment: .leading, spacing: 16) {
        ForEach(groups, id: \.0) { title, colors in
          VStack(alignment: .leading, spacing: 8) {
            Text(title)
              .font(.headline)
              .foregroundStyle(Palette.ink)
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 110), alignment: .leading)], spacing: 10) {
              ForEach(colors, id: \.0) { name, color in
                VStack(alignment: .leading, spacing: 4) {
                  RoundedRectangle(cornerRadius: 6)
                    .fill(color)
                    .strokeBorder(Palette.line)
                    .frame(height: 40)
                  Text(name)
                    .font(.caption)
                    .foregroundStyle(Palette.mute)
                }
              }
            }
          }
        }
      }
      .padding()
      .frame(width: 520)
      .background(Palette.background)
    }
  }

  #Preview("Light") {
    PaletteSwatches()
      .environment(\.colorScheme, .light)
  }

  #Preview("Dark") {
    PaletteSwatches()
      .environment(\.colorScheme, .dark)
  }
#endif
