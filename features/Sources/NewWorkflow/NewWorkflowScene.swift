import SwiftUI
import WindowData

/// One window per draft. Open one with `openWindow(value:)` and a `NewWorkflowWindowData`.
public struct NewWorkflowScene: Scene {
  public init() {}

  public var body: some Scene {
    WindowGroup("New Workflow", for: NewWorkflowWindowData.self) { $data in
      if let data {
        NewWorkflowWindow(data: data)
      }
    }
    .defaultSize(width: 600, height: 500)
    .windowResizability(.contentSize)
    // Drafts aren't saved, so a restored window would be blank.
    .restorationBehavior(.disabled)
  }
}

private struct NewWorkflowWindow: View {
  @State
  private var model: NewWorkflowModel

  init(data: NewWorkflowWindowData) {
    _model = State(wrappedValue: NewWorkflowModel(data: data))
  }

  var body: some View {
    NewWorkflowView(model: model)
  }
}
