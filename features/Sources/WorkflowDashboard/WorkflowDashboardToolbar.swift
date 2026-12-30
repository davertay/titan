import Dependencies
import SwiftUI
import WorkflowDatabase

struct WorkflowDashboardToolbar: ToolbarContent {
  @Bindable
  var model: WorkflowDashboardModel

  var body: some ToolbarContent {
    ToolbarItem {
      Picker("Group workflows", selection: $model.grouping) {
        ForEach(WorkflowGrouping.allCases, id: \.self) { grouping in
          Text(grouping.title)
        }
      }
      .pickerStyle(.segmented)
      .help("Group workflows")
    }
    ToolbarItem {
      Button("Filter", systemImage: "line.3.horizontal.decrease") {
        model.filterButtonTapped()
      }
      .help("Filter workflows")
    }
    ToolbarItem {
      Button("New Workflow", systemImage: "plus") {
        model.newWorkflowButtonTapped()
      }
      .labelStyle(.titleAndIcon)
      .help("Create a workflow")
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
    Color.clear
      .frame(width: 900, height: 100)
      .toolbar { WorkflowDashboardToolbar(model: model) }
  }
#endif
