import Observation
import SwiftUI
import WorkflowDatabase

@MainActor
@Observable
public final class WorkflowCardModel: Identifiable {
  public var row: WorkflowRow

  public init(row: WorkflowRow) {
    self.row = row
  }

  var emoji: String { row.workflow.emoji }
  var title: String { row.workflow.title }
  var number: String { "#\(row.workflow.number)" }
  var statusColor: Color { row.workflow.status.name.color }
  var phaseBar: PhaseBar { PhaseBar(phase: row.workflow.phase, status: row.workflow.status) }
}

extension WorkflowCardModel: Equatable {
  public nonisolated static func == (lhs: WorkflowCardModel, rhs: WorkflowCardModel) -> Bool {
    lhs === rhs
  }
}
