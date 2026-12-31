import WorkflowDatabase

/// Identifies a designer window. Opening an equal value focuses the existing window.
public struct DesignerWindowData: Codable, Hashable, Sendable {
  public let workflowID: Workflow.ID

  public init(workflowID: Workflow.ID) {
    self.workflowID = workflowID
  }
}
