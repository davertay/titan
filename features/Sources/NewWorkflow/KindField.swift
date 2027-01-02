import Design
import SwiftUI
import WorkflowDatabase

struct KindField: View {
  @Binding
  var kind: Workflow.Kind?

  var body: some View {
    Menu {
      Picker("Kind", selection: $kind) {
        Text("None").tag(Workflow.Kind?.none)
        ForEach(Workflow.Kind.allCases, id: \.self) { kind in
          Text(kind.title.localizedCapitalized).tag(Workflow.Kind?.some(kind))
        }
      }
      .pickerStyle(.inline)
    } label: {
      HStack(spacing: 8) {
        Text(kind?.title.localizedCapitalized ?? "Kind: none")
          .fontWeight(kind == nil ? .medium : .semibold)
        Image(systemName: "chevron.down")
          .font(.system(size: 10, weight: .semibold))
      }
      .font(.system(size: 14))
      .foregroundStyle(kind?.color ?? Palette.mute)
      .padding(.horizontal, 12)
      .frame(height: 32)
      .background(kind?.chipColor ?? Palette.chip, in: RoundedRectangle(cornerRadius: 8, style: .circular))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("Kind")
    .accessibilityValue(kind?.title ?? "none")
  }
}
