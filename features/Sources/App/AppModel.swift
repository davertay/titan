import Observation
import WorkflowDashboard
import WorkflowDatabase
import WorkflowDesigner

@MainActor
@Observable
public final class AppModel {
  let dashboard: WorkflowDashboardModel

  /// Set by the view, because only views can read `openWindow`.
  @ObservationIgnored
  var openDesigner: (DesignerWindowData) -> Void = { _ in }

  public init(
    dashboard: WorkflowDashboardModel = WorkflowDashboardModel()
  ) {
    self.dashboard = dashboard
    dashboard.onWorkflowTapped = { [weak self] in self?.workflowTapped($0) }
  }

  func workflowTapped(_ workflowID: Workflow.ID) {
    openDesigner(DesignerWindowData(workflowID: workflowID))
  }
}
