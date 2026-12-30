import Dependencies
import Design
import SwiftUI
import WorkflowCard

struct WorkflowSectionView: View {
  let section: WorkflowSection
  let onChevronTapped: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      WorkflowSectionHeaderView(
        title: section.title,
        count: section.cards.count,
        color: section.status.color,
        onChevronTapped: onChevronTapped
      )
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
    let _ = prepareDependencies { $0.date.now = WorkflowRow.previewNow }
    VStack(spacing: 28) {
      WorkflowSectionView(section: WorkflowSection(status: .running, cards: [WorkflowCardModel(row: .preview())])) {}
      WorkflowSectionView(section: WorkflowSection(status: .parked, cards: [])) {}
    }
    .padding()
    .frame(width: WorkflowCardView.minimumContainerWidth)
  }
#endif
