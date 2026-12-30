import SQLiteData
import WorkflowDatabase

struct WorkflowRow: Equatable, Identifiable, Sendable {
  var workflow: Workflow
  var repoName: String
  var labels: [String]

  var id: Workflow.ID { workflow.id }
}

/// Every workflow, least recently updated first, with its labels in alphabetical order.
struct WorkflowRowsRequest: FetchKeyRequest {
  func fetch(_ db: Database) throws -> [WorkflowRow] {
    let labels = try Dictionary(
      grouping: WorkflowLabel.order(by: \.label).fetchAll(db),
      by: \.workflowID
    )
    return
      try Workflow
      .order { ($0.updatedAt, $0.number) }
      .join(Repo.all) { $0.repoID.eq($1.id) }
      .select { ($0, $1.name) }
      .fetchAll(db)
      .map { workflow, repoName in
        WorkflowRow(
          workflow: workflow,
          repoName: repoName,
          labels: labels[workflow.id, default: []].map(\.label)
        )
      }
  }
}
