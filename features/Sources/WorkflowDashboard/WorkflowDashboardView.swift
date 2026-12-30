import Dependencies
import Design
import SwiftUI
import WorkflowCard
import WorkflowDatabase

public struct WorkflowDashboardView: View {
  @Bindable
  var model: WorkflowDashboardModel

  public init(model: WorkflowDashboardModel) {
    self.model = model
  }

  public var body: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 28) {
        ForEach(model.sections) { section in
          WorkflowSectionView(section: section) {
            model.sectionChevronTapped(section.status)
          }
        }
      }
      .frame(maxWidth: 1180)
      .padding(.horizontal, 30)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity)
    }
    .foregroundStyle(Palette.ink)
    .background(Palette.background)
    .searchable(text: $model.searchText, placement: .toolbar, prompt: "Search title, #number, repo")
    .toolbar { WorkflowDashboardToolbar(model: model) }
    .frame(minWidth: WorkflowCardView.minimumContainerWidth)
  }
}

#if DEBUG
  #Preview("Sample data") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
      try $0.seedDatabaseForPreviews()
    } operation: {
      WorkflowDashboardModel()
    }
    WorkflowDashboardView(model: model)
      .frame(width: 1000, height: 900)
  }

  #Preview("Empty") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
    } operation: {
      WorkflowDashboardModel()
    }
    WorkflowDashboardView(model: model)
      .frame(width: 1000, height: 500)
  }
#endif
