import Foundation
import WorkflowDatabase

/// Identifies one draft. Use a new `id` to open another New Workflow window.
public struct NewWorkflowWindowData: Codable, Hashable, Sendable {
  public let id: UUID
  /// The kind the draft starts with.
  public let kind: Workflow.Kind?

  public init(id: UUID, kind: Workflow.Kind? = nil) {
    self.id = id
    self.kind = kind
  }
}
