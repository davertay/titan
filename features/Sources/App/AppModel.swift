import CampaignDashboard
import Observation
import WorkflowDashboard

@MainActor
@Observable
public final class AppModel {
  let dashboard: WorkflowDashboardModel
  let campaigns: CampaignDashboardModel

  public init(
    dashboard: WorkflowDashboardModel = WorkflowDashboardModel(),
    campaigns: CampaignDashboardModel = CampaignDashboardModel()
  ) {
    self.dashboard = dashboard
    self.campaigns = campaigns
  }
}
