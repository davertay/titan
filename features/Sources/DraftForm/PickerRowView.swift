import Design
import SwiftUI

/// A row in a popover the user picks from.
public struct PickerRowView: View {
  private let title: String
  private let systemImage: String?
  private let onTapped: () -> Void

  @State
  private var isHovered = false

  private let shape = RoundedRectangle(cornerRadius: 6, style: .circular)

  public init(title: String, systemImage: String?, onTapped: @escaping () -> Void) {
    self.title = title
    self.systemImage = systemImage
    self.onTapped = onTapped
  }

  public var body: some View {
    Button(action: onTapped) {
      HStack(spacing: 6) {
        Image(systemName: systemImage ?? "checkmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Palette.needsYou)
          .opacity(systemImage == nil ? 0 : 1)
          .frame(width: 16)
          .accessibilityHidden(true)
        Text(title)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .font(.system(size: 13))
      .padding(.horizontal, 6)
      .frame(height: 26)
      .background(isHovered ? Palette.chip : .clear, in: shape)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }
}
