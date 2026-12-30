import Dependencies
import SwiftUI
import WorkflowDashboard
import WorkflowDatabase

public struct AppContentView: View {
  @Bindable
  var model: AppModel

  public init(model: AppModel) {
    self.model = model
  }

  public var body: some View {
    WorkflowDashboardView(model: model.dashboard)
      .frame(minWidth: 880, minHeight: 320)
  }
}

#if DEBUG
  #Preview {
    let _ = prepareDependencies {
      try! $0.bootstrapDatabase()
      try! $0.seedDatabaseForPreviews()
    }
    AppContentView(model: AppModel())
  }
#endif
