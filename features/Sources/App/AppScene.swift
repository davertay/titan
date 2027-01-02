import CampaignDashboard
import NewCampaign
import NewWorkflow
import PreviewHarness
import SwiftUI
import WorkflowDesigner

public struct AppScene: Scene {
  @Bindable
  var model: AppModel

  #if DEBUG
    private let previewScreen = PreviewLaunch.requestedScreen(in: PreviewScreen.all)
  #endif

  public init(model: AppModel) {
    self.model = model
  }

  public var body: some Scene {
    Window("Workflows", id: "workflows") {
      #if DEBUG
        if let previewScreen {
          PreviewScreenView(screen: previewScreen)
        } else {
          AppContentView(model: model)
        }
      #else
        AppContentView(model: model)
      #endif
    }

    CampaignDashboardScene(model: model.campaigns)
    WorkflowDesignerScene()
    NewWorkflowScene()
    NewCampaignScene()
  }
}
