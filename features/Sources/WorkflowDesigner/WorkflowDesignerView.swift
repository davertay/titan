import Dependencies
import Design
import SwiftUI
import WindowData
import WorkflowDatabase

struct WorkflowDesignerView: View {
  let model: WorkflowDesignerModel

  var body: some View {
    Group {
      if model.workflow == nil {
        ContentUnavailableView(
          "Workflow Not Found",
          systemImage: "questionmark.square.dashed",
          description: Text("It may have been deleted.")
        )
      } else {
        ContentUnavailableView("Design", systemImage: "pencil.and.outline", description: Text("Nothing here yet."))
      }
    }
    .frame(minWidth: 640, maxWidth: .infinity, minHeight: 400, maxHeight: .infinity)
    .foregroundStyle(Palette.ink)
    .background(Palette.background)
    .navigationTitle(model.windowTitle)
    .navigationSubtitle(model.windowSubtitle)
  }
}

#if DEBUG
  #Preview("Sample data") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
      try $0.seedDatabaseForPreviews()
    } operation: {
      WorkflowDesignerModel(data: DesignerWindowData(workflowID: UUID(1)))
    }
    WorkflowDesignerView(model: model)
  }

  #Preview("Not found") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
    } operation: {
      WorkflowDesignerModel(data: DesignerWindowData(workflowID: UUID(1)))
    }
    WorkflowDesignerView(model: model)
  }
#endif
