import Design
import SwiftUI
import WorkflowDatabase

/// Opens a blank draft when clicked. Press and hold to choose its kind first.
struct NewWorkflowButton: View {
  let model: WorkflowDashboardModel

  @Environment(\.openWindow)
  private var openWindow

  var body: some View {
    Menu {
      Section("Kind") {
        ForEach(Workflow.Kind.allCases, id: \.self) { kind in
          Button(kind.title.localizedCapitalized) {
            model.newWorkflowButtonTapped(kind: kind) { openWindow(value: $0) }
          }
        }
      }
    } label: {
      Label("New Workflow", systemImage: "plus")
        .labelStyle(.titleAndIcon)
    } primaryAction: {
      model.newWorkflowButtonTapped { openWindow(value: $0) }
    }
    .menuIndicator(.hidden)
    .help("Create a workflow. Press and hold to choose its kind.")
  }
}
