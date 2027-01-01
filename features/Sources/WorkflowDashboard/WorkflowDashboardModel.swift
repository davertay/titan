import Combine
import Foundation
import Observation
import SQLiteData
import WindowData
import WorkflowCard
import WorkflowDatabase

@MainActor
@Observable
public final class WorkflowDashboardModel {
  private(set) var sections: [WorkflowSection] = []
  var searchText = ""
  var grouping = WorkflowGrouping.flat

  @ObservationIgnored
  @Dependency(\.uuid)
  private var uuid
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

  func newWorkflowButtonTapped(kind: Workflow.Kind? = nil, openWindow: (NewWorkflowWindowData) -> Void) {
    openWindow(NewWorkflowWindowData(id: uuid(), kind: kind))
  }

  func sectionChevronTapped(_ status: Workflow.Status.Name) {}

  private func update(with rows: [WorkflowRow]) {
    let updatedCards = rows.map { row in
      guard let card = cards[row.id] else { return WorkflowCardModel(row: row) }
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
