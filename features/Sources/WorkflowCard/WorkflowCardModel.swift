import Dependencies
import Foundation
import Observation
import SwiftUI
import WorkflowDatabase

@MainActor
@Observable
public final class WorkflowCardModel: Identifiable {
  public var row: WorkflowRow

  @ObservationIgnored
  @Dependency(\.date.now)
  private var now
  private let onTapped: () -> Void

  public init(row: WorkflowRow, onTapped: @escaping () -> Void = {}) {
    self.row = row
    self.onTapped = onTapped
  }

  var emoji: String { row.workflow.emoji }
  var title: String { row.workflow.title }
  var number: String { "#\(row.workflow.number)" }
  var statusColor: Color { row.workflow.status.name.color }
  var phaseBar: PhaseBar { PhaseBar(phase: row.workflow.phase, status: row.workflow.status) }
  var nowLine: NowLine { NowLine(text: row.workflow.nowLine, status: row.workflow.status) }
  var kind: Workflow.Kind? { row.workflow.kind }
  /// In display order, unlike `row.labels`.
  var labels: [String] { row.labels.sorted(using: .localizedStandard) }
  var repoName: String { row.repoName }
  /// Relative to the current date, so read it again to refresh it.
  var metrics: WorkflowMetrics { WorkflowMetrics(workflow: row.workflow, now: now) }

  /// How much of the status color is mixed into the card's background.
  var tint: Double {
    switch row.workflow.status {
    case .needsYou, .running, .inReview: 0.05
    case .done: 0.11
    case .parked: 0
    }
  }

  var hasDashedBorder: Bool { row.workflow.status == .parked }

  func cardTapped() {
    onTapped()
  }

  func pullRequestLinkTapped() {}
}

extension WorkflowCardModel: Equatable {
  public nonisolated static func == (lhs: WorkflowCardModel, rhs: WorkflowCardModel) -> Bool {
    lhs === rhs
  }
}
