import Observation
import WorkflowDashboard

@MainActor
@Observable
public final class AppModel {
  let dashboard = WorkflowDashboardModel()

  public init() {}
}
