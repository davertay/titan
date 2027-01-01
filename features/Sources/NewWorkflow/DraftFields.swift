import Design
import SwiftUI
import WorkflowDatabase

struct FieldView<Content: View>: View {
  let title: String
  let content: Content

  init(_ title: String, @ViewBuilder content: () -> Content) {
    self.title = title
    self.content = content()
  }

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      Text(title)
        .font(.system(size: 14, weight: .semibold))
        .accessibilityHidden(true)
      content
        .controlSize(.large)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
  }
}

struct KindField: View {
  @Binding
  var kind: Workflow.Kind?

  var body: some View {
    Menu {
      Picker("Kind", selection: $kind) {
        Text("None").tag(Workflow.Kind?.none)
        ForEach(Workflow.Kind.allCases, id: \.self) { kind in
          Text(kind.title.localizedCapitalized).tag(Workflow.Kind?.some(kind))
        }
      }
      .pickerStyle(.inline)
    } label: {
      HStack(spacing: 8) {
        Text(kind?.title.localizedCapitalized ?? "Kind: none")
          .fontWeight(kind == nil ? .medium : .semibold)
        Image(systemName: "chevron.down")
          .font(.system(size: 10, weight: .semibold))
      }
      .font(.system(size: 14))
      .foregroundStyle(kind?.color ?? Palette.mute)
      .padding(.horizontal, 12)
      .frame(height: 32)
      .background(kind?.chipColor ?? Palette.chip, in: RoundedRectangle(cornerRadius: 8, style: .circular))
    }
    .menuStyle(.button)
    .buttonStyle(.plain)
    .menuIndicator(.hidden)
    .fixedSize()
    .accessibilityLabel("Kind")
    .accessibilityValue(kind?.title ?? "none")
  }
}

struct AgentField: View {
  @Bindable
  var model: NewWorkflowModel

  var body: some View {
    Menu(title) {
      Picker("Model", selection: $model.draft.agent.model) {
        ForEach(model.options.models, id: \.self) { Text($0).tag(String?.some($0)) }
      }
      Picker("Effort", selection: $model.draft.agent.effort) {
        ForEach(model.options.efforts, id: \.self) { Text($0).tag(String?.some($0)) }
      }
      Divider()
      Button("Use the Default") {
        model.resetAgentTapped()
      }
      .disabled(model.draft.agent == model.options.defaultAgent)
    }
    .pickerStyle(.inline)
    .disabled(model.options.models.isEmpty && model.options.efforts.isEmpty)
    .accessibilityLabel("Model and effort")
    .accessibilityValue(title)
  }

  private var title: String { model.draft.agent.title ?? "Not available yet" }
}

struct LabelsField: View {
  @Bindable
  var model: NewWorkflowModel

  var body: some View {
    Button {
      model.labelsButtonTapped()
    } label: {
      HStack {
        Text(model.labelsTitle)
          .lineLimit(1)
        Image(systemName: "chevron.down")
          .font(.system(size: 10, weight: .semibold))
      }
    }
    .accessibilityLabel("Labels")
    .accessibilityValue(model.labelsTitle)
    .popover(isPresented: $model.isShowingLabels, arrowEdge: .bottom) {
      VStack(alignment: .leading, spacing: 8) {
        TextField("Find or add a label", text: $model.labelSearch)
          .textFieldStyle(.roundedBorder)
          .onSubmit { model.labelSearchSubmitted() }
        ScrollView {
          VStack(alignment: .leading, spacing: 6) {
            ForEach(model.matchingLabels, id: \.self) { label in
              Toggle(
                label,
                isOn: Binding {
                  model.draft.labels.contains(label)
                } set: { _ in
                  model.labelTapped(label)
                }
              )
            }
            if let newLabel = model.newLabel {
              Button("Add “\(newLabel)”", systemImage: "plus") {
                model.labelSearchSubmitted()
              }
              .buttonStyle(.plain)
            }
          }
          .frame(maxWidth: .infinity, alignment: .leading)
        }
        .frame(height: 200)
      }
      .padding(12)
      .frame(width: 240)
    }
  }
}
