import SwiftUI

/// Shared colors that adapt to light and dark appearance.
public enum Palette {
  public static let background = Color(light: 0xF3F3F1, dark: 0x111214)
  public static let panel = Color(light: 0xFFFFFF, dark: 0x1A1B1F)
  public static let ink = Color(light: 0x17181C, dark: 0xECECEE)
  public static let mute = Color(light: 0x5D6068, dark: 0xA1A4AD)
  public static let line = Color(light: 0xE2E2DF, dark: 0x2C2E34)

  public static let needsYou = Color(light: 0x1D5FD6, dark: 0x6EA2FF)
  public static let running = Color(light: 0xD9480F, dark: 0xFF8A4C)
  public static let inReview = Color(light: 0x7548C9, dark: 0xB49CFF)
  public static let done = Color(light: 0x1B7A3A, dark: 0x5FCF84)
  public static let parked = Color(light: 0x6B6F78, dark: 0x9A9EA8)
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
