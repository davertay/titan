import App
import Dependencies
import SwiftUI

@main
struct titanApp: App {
  @State
  private var model: AppModel

  init() {
    prepareDependencies {
      try! $0.bootstrapDatabaseForLaunch()
    }
    _model = State(wrappedValue: AppModel())
  }

  var body: some Scene {
    AppScene(model: model)
  }
}
