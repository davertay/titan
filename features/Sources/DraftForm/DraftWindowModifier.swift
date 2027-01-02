import Design
import SwiftUI

extension View {
  /// Adds the colors, title and alerts of a draft window.
  public func draftWindow(title: String, model: some DraftFormModel) -> some View {
    modifier(DraftWindowModifier(title: title, model: model))
  }
}

private struct DraftWindowModifier<Model: DraftFormModel>: ViewModifier {
  let title: String
  let model: Model

  func body(content: Content) -> some View {
    content
      .foregroundStyle(Palette.ink)
      .background(Palette.panel)
      .navigationTitle(title)
      .navigationSubtitle(model.windowSubtitle)
      .dismissalConfirmationDialog("Discard this draft?", shouldPresent: model.shouldConfirmClose) {
        Button("Discard Draft", role: .destructive) {}
        Button("Keep Editing", role: .cancel) {}
      } message: {
        Text("What you entered hasn't been saved.")
      }
      .alert(
        "Something went wrong",
        isPresented: Binding {
          model.errorMessage != nil
        } set: {
          if !$0 { model.errorMessage = nil }
        }
      ) {
      } message: {
        Text(model.errorMessage ?? "")
      }
  }
}
