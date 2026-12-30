import Foundation
import WorkflowDatabase

/// Everything a card shows about one workflow.
public struct WorkflowRow: Equatable, Identifiable, Sendable {
  public var workflow: Workflow
  public var repoName: String
  public var labels: [String]

  public var id: Workflow.ID { workflow.id }

  public init(workflow: Workflow, repoName: String, labels: [String]) {
    self.workflow = workflow
    self.repoName = repoName
    self.labels = labels
  }
}

#if DEBUG
  extension WorkflowRow {
    public static func preview(
      number: Int = 6,
      title: String = "Rate-limit dashboard API",
      kind: Workflow.Kind? = .feature,
      status: Workflow.Status = .running,
      phase: Workflow.Phase = .execute,
      nowLine: String = "Executing issue 4 of 7: token bucket middleware",
      labels: [String] = ["security"]
    ) -> Self {
      WorkflowRow(
        workflow: Workflow(
          id: UUID(),
          number: number,
          emoji: "🐝",
          title: title,
          repoID: UUID(),
          kind: kind,
          status: status,
          phase: phase,
          nowLine: nowLine,
          spend: 5.60,
          turns: 93,
          host: "Sprite",
          updatedAt: Date(timeIntervalSince1970: 1_234_567_890)
        ),
        repoName: "ledger-api",
        labels: labels
      )
    }
  }
#endif
