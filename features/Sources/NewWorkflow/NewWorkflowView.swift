import Dependencies
import Design
import SwiftUI
import WindowData
import WorkflowDatabase

struct NewWorkflowView: View {
  @Bindable
  var model: NewWorkflowModel

  @State
  private var isIconHovered = false

  @Environment(\.dismiss)
  private var dismiss

  var body: some View {
    VStack(alignment: .leading, spacing: 18) {
      header
      DraftDetailsView(model: model)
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
      footer
    }
    .padding(22)
    .frame(minWidth: 560, idealWidth: 600, maxWidth: 800, minHeight: 480, maxHeight: 900)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
    .navigationTitle("New Workflow")
    .navigationSubtitle(model.windowSubtitle)
    .dismissalConfirmationDialog("Discard this draft?", shouldPresent: model.shouldConfirmClose) {
      Button("Discard Draft", role: .destructive) {}
      Button("Keep Editing", role: .cancel) {}
    } message: {
      Text("What you entered hasn't been saved.")
    }
    .alert(
      "Something went wrong",
      isPresented: Binding {
        model.errorMessage != nil
      } set: {
        if !$0 { model.errorMessage = nil }
      }
    ) {
    } message: {
      Text(model.errorMessage ?? "")
    }
  }

  private var header: some View {
    HStack(spacing: 11) {
      Button {
        model.emojiTapped()
      } label: {
        Text(model.draft.emoji)
          .font(.system(size: 25))
          .frame(width: 40, height: 40)
          .background {
            RoundedRectangle(cornerRadius: 10, style: .circular)
              .fill(Palette.chip)
              .strokeBorder(iconBorderColor)
          }
      }
      .buttonStyle(.plain)
      .simultaneousGesture(
        LongPressGesture().onEnded { _ in model.emojiLongPressed() }
      )
      .help("Pick another emoji. Press and hold to choose one.")
      .accessibilityLabel("Pick another emoji")
      .accessibilityValue(model.draft.emoji)
      .accessibilityAction(named: "Choose an emoji") { model.emojiLongPressed() }
      .onHover { isIconHovered = $0 }
      .popover(isPresented: $model.isShowingEmojis, arrowEdge: .bottom) {
        EmojiPickerView(selection: model.draft.emoji) {
          model.emojiPicked($0)
        } onShuffleTapped: {
          model.shuffleEmojiTapped()
        }
      }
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

  private var footer: some View {
    HStack {
      Text("⌘↩ to start")
        .foregroundStyle(Palette.mute)
      Spacer()
      Button("Cancel") { dismiss() }
        .keyboardShortcut(.cancelAction)
      Button("Start Design") {
        model.startButtonTapped()
      }
      .buttonStyle(.borderedProminent)
      .tint(Palette.needsYou)
      .keyboardShortcut(.return, modifiers: .command)
    }
    .controlSize(.large)
  }

  private var iconBorderColor: Color {
    isIconHovered ? Palette.mute : Palette.line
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
