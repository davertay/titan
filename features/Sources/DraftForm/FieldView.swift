import Design
import SwiftUI

public struct FieldView<Content: View>: View {
  private let title: String
  private let isOptional: Bool
  private let content: Content

  public init(_ title: String, isOptional: Bool = false, @ViewBuilder content: () -> Content) {
    self.title = title
    self.isOptional = isOptional
    self.content = content()
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      FieldTitleView(title: title, isOptional: isOptional)
        .accessibilityHidden(true)
      content
        .controlSize(.large)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct FieldTitleView: View {
  let title: String
  let isOptional: Bool

  var body: some View {
    Text("\(title)\(Text(isOptional ? " Optional" : "").fontWeight(.regular).foregroundStyle(Palette.mute))")
      .font(.system(size: 14, weight: .semibold))
  }
}
