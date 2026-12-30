import WorkflowDatabase

struct PhaseBar: Equatable {
  enum Segment {
    case complete
    case current
    case upcoming
  }

  /// One per phase, in order.
  let segments: [Segment]
  let isPulsing: Bool
  let accessibilityLabel: String

  init(phase: Workflow.Phase, status: Workflow.Status) {
    let phases = Workflow.Phase.allCases
    let current = phases.firstIndex(of: phase)!
    isPulsing = status == .running
    if status == .done {
      segments = phases.map { _ in .complete }
      accessibilityLabel = "Done, all \(phases.count) phases complete"
    } else {
      segments = phases.indices.map { $0 < current ? .complete : $0 == current ? .current : .upcoming }
      accessibilityLabel = "\(phase.title), \(current + 1) of \(phases.count)"
    }
  }
}

extension Workflow.Phase {
  fileprivate var title: String {
    switch self {
    case .design: "Design"
    case .allocate: "Allocate"
    case .execute: "Execute"
    case .review: "Review"
    case .try: "Try"
    case .pr: "PR"
    }
  }
}
