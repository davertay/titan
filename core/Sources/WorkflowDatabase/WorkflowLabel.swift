import Foundation
import SQLiteData

@Table
public struct WorkflowLabel: Equatable, Sendable {
  public let workflowID: Workflow.ID
  public var label: String

  public init(workflowID: Workflow.ID, label: String) {
    self.workflowID = workflowID
    self.label = label
  }
}
