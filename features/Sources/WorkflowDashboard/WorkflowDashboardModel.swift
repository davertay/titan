import Combine
import Foundation
import Observation
import SQLiteData
import WorkflowCard
import WorkflowDatabase

@MainActor
@Observable
public final class WorkflowDashboardModel {
  private(set) var sections: [WorkflowSection] = []
  var searchText = ""
  var grouping = WorkflowGrouping.flat

  @ObservationIgnored
  public var onWorkflowTapped: (Workflow.ID) -> Void = { _ in }

  @ObservationIgnored
  @Fetch(WorkflowRowsRequest())
  private var rows: [WorkflowRow] = []
  @ObservationIgnored
  private var cards: [Workflow.ID: WorkflowCardModel] = [:]
  @ObservationIgnored
  private var rowsSubscription: AnyCancellable?

  public init() {
    update(with: rows)
    // Changes are published on the database's queue.
    rowsSubscription = $rows.publisher
      .receive(on: DispatchQueue.main)
      .sink { [weak self] rows in
        MainActor.assumeIsolated { self?.update(with: rows) }
      }
  }

  func filterButtonTapped() {}

  func newWorkflowButtonTapped() {}

  func sectionChevronTapped(_ status: Workflow.Status.Name) {}

  private func update(with rows: [WorkflowRow]) {
    let updatedCards = rows.map { row in
      guard let card = cards[row.id] else {
        return WorkflowCardModel(row: row) { [weak self] in
          self?.onWorkflowTapped(row.id)
        }
      }
      if card.row != row {
        card.row = row
      }
      return card
    }
    cards = Dictionary(uniqueKeysWithValues: updatedCards.map { ($0.row.id, $0) })

    let cardsByStatus = Dictionary(grouping: updatedCards, by: \.row.workflow.status.name)
    let updatedSections = Workflow.Status.Name.allCases.map { status in
      let oldestFirst = cardsByStatus[status, default: []]
      return WorkflowSection(
        status: status,
        cards: status == .needsYou ? oldestFirst : oldestFirst.reversed()
      )
    }
    if sections != updatedSections {
      sections = updatedSections
    }
  }
}
