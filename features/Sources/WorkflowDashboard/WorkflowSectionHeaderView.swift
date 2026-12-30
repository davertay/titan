import Design
import SwiftUI

struct WorkflowSectionHeaderView: View {
  let title: String
  let count: Int
  let color: Color
  let onChevronTapped: () -> Void

  var body: some View {
    HStack(spacing: 10) {
      Button("Collapse", systemImage: "chevron.down", action: onChevronTapped)
        .labelStyle(.iconOnly)
        .buttonStyle(.plain)
        .font(.system(size: 12, weight: .semibold))
        .foregroundStyle(Palette.mute)
      Circle()
        .fill(color)
        .frame(width: 10, height: 10)
      Text(title)
        .font(.system(size: 17, weight: .bold))
      Text(count, format: .number)
        .font(.system(size: 13, weight: .semibold))
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 2)
        .background(color.opacity(0.14), in: .capsule)
      Rectangle()
        .fill(Palette.line)
        .frame(height: 1)
        .padding(.leading, 6)
    }
    .padding(.vertical, 8)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isHeader)
  }
}

#Preview {
  WorkflowSectionHeaderView(title: "Needs You", count: 5, color: Palette.needsYou) {}
    .padding()
    .frame(width: 600)
}
