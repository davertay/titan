import Observation
import SQLiteData
import WorkflowDatabase

@MainActor
@Observable
public final class WorkflowDashboardModel {
  @ObservationIgnored
  @Fetch(WorkflowRowsRequest())
  private var rows: [WorkflowRow] = []

  public init() {}

  var sections: [WorkflowSection] {
    let rowsByStatus = Dictionary(grouping: rows, by: \.workflow.status.name)
    return Workflow.Status.Name.allCases.map { status in
      let oldestFirst = rowsByStatus[status, default: []]
      return WorkflowSection(
        status: status,
        rows: status == .needsYou ? oldestFirst : oldestFirst.sorted(by: isNewer)
      )
    }
  }
}

// Reversing the oldest-first rows instead would also reverse the numbers of workflows updated together.
private func isNewer(_ lhs: WorkflowRow, _ rhs: WorkflowRow) -> Bool {
  (rhs.workflow.updatedAt, lhs.workflow.number) < (lhs.workflow.updatedAt, rhs.workflow.number)
}
