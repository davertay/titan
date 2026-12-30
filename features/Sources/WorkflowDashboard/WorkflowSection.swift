import WorkflowDatabase

struct WorkflowSection: Equatable, Identifiable {
  let status: Workflow.Status.Name
  var rows: [WorkflowRow]

  var id: Workflow.Status.Name { status }

  var title: String {
    switch status {
    case .needsYou: "Needs You"
    case .running: "Running"
    case .inReview: "In Review"
    case .done: "Done"
    case .parked: "Parked"
    }
  }
}
