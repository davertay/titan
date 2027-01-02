import SwiftUI

public struct CampaignDashboardScene: Scene {
  private let model: CampaignDashboardModel

  public init(model: CampaignDashboardModel) {
    self.model = model
  }

  public var body: some Scene {
    Window("Campaigns", id: "campaigns") {
      CampaignDashboardView(model: model)
    }
    .defaultSize(width: 960, height: 640)
  }
}
