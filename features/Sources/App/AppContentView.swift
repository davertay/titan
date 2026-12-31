import Dependencies
import SwiftUI
import WorkflowDashboard
import WorkflowDatabase
import WorkflowDesigner

public struct AppContentView: View {
  @Bindable
  var model: AppModel

  @Environment(\.openWindow)
  private var openWindow

  public init(model: AppModel) {
    self.model = model
  }

  public var body: some View {
    WorkflowDashboardView(model: model.dashboard) { workflowID in
      openWindow(value: DesignerWindowData(workflowID: workflowID))
    }
    .frame(minHeight: 320)
  }
}

#if DEBUG
  #Preview {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
      try $0.seedDatabaseForPreviews()
    } operation: {
      AppModel()
    }
    AppContentView(model: model)
  }
#endif
