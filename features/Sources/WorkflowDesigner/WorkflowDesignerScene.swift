import SwiftUI
import WindowData

/// One designer window per workflow. Open one with `openWindow(value:)` and a `DesignerWindowData`.
public struct WorkflowDesignerScene: Scene {
  public init() {}

  public var body: some Scene {
    WindowGroup("Designer", for: DesignerWindowData.self) { $data in
      if let data {
        WorkflowDesignerWindow(data: data)
      }
    }
    .defaultSize(width: 1100, height: 720)
    // Not `commandsRemoved()`, which also removes the dashboard from the Window menu.
    .commands {
      // The default New item would open a window without a workflow.
      CommandGroup(replacing: .newItem) {}
    }
  }
}

private struct WorkflowDesignerWindow: View {
  @State
  private var model: WorkflowDesignerModel

  init(data: DesignerWindowData) {
    _model = State(wrappedValue: WorkflowDesignerModel(data: data))
  }

  var body: some View {
    WorkflowDesignerView(model: model)
  }
}
