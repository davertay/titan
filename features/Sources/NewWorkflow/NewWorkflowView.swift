import Dependencies
import Design
import DraftForm
import SwiftUI
import WindowData
import WorkflowDatabase

struct NewWorkflowView: View {
  @Bindable
  var model: NewWorkflowModel

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      header
      DraftDetailsView(
        model: model,
        title: "What do you want to work on?",
        placeholder: "A sentence is enough, or paste an issue link. The agent will ask about the rest."
      )
      if model.repos.isEmpty {
        noRepos
      } else {
        repoFields
      }
      HStack(alignment: .top, spacing: 14) {
        FieldView("Labels") { LabelsField(model: model) }
        FieldView("Model and effort") { AgentField(model: model) }
      }
      Divider()
      DraftFooterView(model: model)
    }
    .padding(22)
    .frame(minWidth: 560, idealWidth: 600, maxWidth: 800, minHeight: 480, maxHeight: 900)
    .draftWindow(title: "New Workflow", model: model)
  }

  private var header: some View {
    HStack(spacing: 11) {
      DraftEmojiButton(model: model)
      Text("New Workflow")
        .font(.system(size: 18, weight: .bold))
      Spacer()
      KindField(kind: $model.draft.kind)
    }
  }

  private var repoFields: some View {
    HStack(alignment: .top, spacing: 14) {
      FieldView("Repo") {
        Picker("Repo", selection: $model.draft.repoID) {
          ForEach(model.repos) { Text($0.name).tag(Repo.ID?.some($0.id)) }
        }
        .labelsHidden()
      }
      FieldView("Start from") {
        Picker("Start from", selection: $model.draft.baseBranch) {
          if model.options.branches.isEmpty {
            Text("Not available yet").tag(String?.none)
          }
          ForEach(model.options.branches, id: \.self) { Text($0).tag(String?.some($0)) }
        }
        .labelsHidden()
        .disabled(model.options.branches.isEmpty)
      }
    }
  }

  private var noRepos: some View {
    HStack {
      VStack(alignment: .leading, spacing: 2) {
        Text("Choose a repo to work in").bold()
        Text("Any folder on this Mac with a git repo.").foregroundStyle(Palette.mute)
      }
      Spacer()
      Button("Choose Folder…") {}
        .disabled(true)
        .help("Not available yet")
    }
    .padding(14)
    .overlay {
      RoundedRectangle(cornerRadius: 10, style: .circular)
        .strokeBorder(Palette.mute, style: StrokeStyle(lineWidth: 1, dash: [3, 3]))
    }
  }
}

#if DEBUG
  #Preview("Sample data") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
      try $0.seedDatabaseForPreviews()
    } operation: {
      NewWorkflowModel(data: NewWorkflowWindowData(id: UUID(1), kind: .feature), options: .preview)
    }
    NewWorkflowView(model: model)
  }

  #Preview("As launched") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
      try $0.seedDatabaseForPreviews()
    } operation: {
      NewWorkflowModel(data: NewWorkflowWindowData(id: UUID(1)))
    }
    NewWorkflowView(model: model)
  }

  #Preview("No repos") {
    let model = try! withDependencies {
      try $0.bootstrapDatabase()
    } operation: {
      NewWorkflowModel(data: NewWorkflowWindowData(id: UUID(1)))
    }
    NewWorkflowView(model: model)
  }
#endif
