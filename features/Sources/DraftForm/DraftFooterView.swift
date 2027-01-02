import Design
import SwiftUI

public struct DraftFooterView<Model: DraftFormModel>: View {
  private let model: Model

  @Environment(\.dismiss)
  private var dismiss

  public init(model: Model) {
    self.model = model
  }

  public var body: some View {
    HStack {
      Text("⌘↩ to start")
        .foregroundStyle(Palette.mute)
      Spacer()
      Button("Cancel") { dismiss() }
        .keyboardShortcut(.cancelAction)
      Button("Start Design") {
        model.startButtonTapped()
      }
      .buttonStyle(.borderedProminent)
      .tint(Palette.needsYou)
      .keyboardShortcut(.return, modifiers: .command)
    }
    .controlSize(.large)
  }
}
