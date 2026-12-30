import Design
import SwiftUI
import WorkflowDatabase

struct WorkflowSectionView: View {
  let section: WorkflowSection

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      WorkflowSectionHeaderView(title: section.title, count: section.rows.count, color: section.status.color)
      if section.rows.isEmpty {
        Text("Nothing here.")
          .font(.system(size: 14))
          .foregroundStyle(Palette.mute)
          .padding(EdgeInsets(top: 10, leading: 2, bottom: 4, trailing: 2))
      } else {
        LazyVStack(alignment: .leading, spacing: 8) {
          ForEach(section.rows) { row in
            WorkflowRowView(row: row)
          }
        }
      }
    }
  }
}

extension Workflow.Status.Name {
  fileprivate var color: Color {
    switch self {
    case .needsYou: Palette.needsYou
    case .running: Palette.running
    case .inReview: Palette.inReview
    case .done: Palette.done
    case .parked: Palette.parked
    }
  }
}

#if DEBUG
  #Preview {
    VStack(spacing: 28) {
      WorkflowSectionView(section: WorkflowSection(status: .running, rows: [.preview]))
      WorkflowSectionView(section: WorkflowSection(status: .parked, rows: []))
    }
    .padding()
    .frame(width: 600)
  }
#endif
