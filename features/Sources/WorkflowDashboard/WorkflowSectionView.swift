import Dependencies
import Design
import SwiftUI
import WorkflowCard
import WorkflowDatabase

struct WorkflowSectionView: View {
  let section: WorkflowSection
  let model: WorkflowDashboardModel

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      WorkflowSectionHeaderView(
        title: section.title,
        count: section.cards.count,
        color: section.status.color
      ) {
        model.sectionChevronTapped(section.status)
      }
      if section.cards.isEmpty {
        Text("Nothing here.")
          .font(.system(size: 14))
          .foregroundStyle(Palette.mute)
          .padding(EdgeInsets(top: 10, leading: 2, bottom: 4, trailing: 2))
      } else {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(section.cards) { card in
            WorkflowCardView(model: card)
          }
        }
      }
    }
  }
}

#if DEBUG
  #Preview {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
    } operation: {
      WorkflowDashboardModel()
    }
    let _ = prepareDependencies { $0.date.now = WorkflowRow.previewNow }
    VStack(spacing: 28) {
      WorkflowSectionView(
        section: WorkflowSection(status: .running, cards: [WorkflowCardModel(row: .preview())]),
        model: model
      )
      WorkflowSectionView(
        section: WorkflowSection(status: .parked, cards: []),
        model: model
      )
    }
    .padding()
    .frame(width: WorkflowCardView.minimumContainerWidth)
  }
#endif
