import Observation
import SQLiteData
import WindowData
import WorkflowDatabase

@MainActor
@Observable
final class WorkflowDesignerModel {
  @ObservationIgnored
  @FetchOne
  var workflow: Workflow?

  init(data: DesignerWindowData) {
    _workflow = FetchOne(wrappedValue: nil, Workflow.find(data.workflowID))
  }

  var windowTitle: String {
    guard let workflow else { return "Workflow Not Found" }
    return "\(workflow.emoji) \(workflow.title)"
  }

  var windowSubtitle: String {
    guard let workflow else { return "" }
    return "#\(workflow.number)"
  }
}
