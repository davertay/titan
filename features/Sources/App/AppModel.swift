import Observation
import WorkflowDashboard

@MainActor
@Observable
public final class AppModel {
  let dashboard: WorkflowDashboardModel

  public init(
    dashboard: WorkflowDashboardModel = WorkflowDashboardModel()
  ) {
    self.dashboard = dashboard
  }
}
