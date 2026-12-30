import App
import Dependencies
import SwiftUI
import WorkflowDatabase

@main
struct titanApp: App {
  @State
  private var model: AppModel

  init() {
    prepareDependencies {
      try! $0.bootstrapDatabase()
    }
    _model = State(wrappedValue: AppModel())
  }

  var body: some Scene {
    AppScene(model: model)
  }
}
