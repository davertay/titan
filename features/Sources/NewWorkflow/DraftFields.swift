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
    HStack(spacing: 8) {
      Button {
        model.labelsButtonTapped()
      } label: {
        HStack {
          Text("Choose")
          Image(systemName: "chevron.down")
            .font(.system(size: 10, weight: .semibold))
        }
      }
      .fixedSize()
      .accessibilityLabel("Choose labels")
      .popover(isPresented: $model.isShowingLabels, arrowEdge: .bottom) {
        LabelPickerView(model: model)
      }
      // Wrapping would move the popover while the user is clicking in it.
      ScrollView(.horizontal) {
        HStack(spacing: 5) {
          ForEach(model.chosenLabels, id: \.self) { ChipView(text: $0) }
        }
      }
      .scrollIndicators(.never)
    }
  }
}

private struct LabelPickerView: View {
  @Bindable
  var model: NewWorkflowModel

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Find or add a label", text: $model.labelSearch)
        .textFieldStyle(.roundedBorder)
        .onSubmit { model.labelSearchSubmitted() }
      ScrollView {
        VStack(spacing: 0) {
          ForEach(model.matchingLabels, id: \.self) { label in
            let isChosen = model.draft.labels.contains(label)
            LabelRowView(title: label, systemImage: isChosen ? "checkmark" : nil) {
              model.labelTapped(label)
            }
            .accessibilityAddTraits(isChosen ? .isSelected : [])
          }
          if let newLabel = model.newLabel {
            LabelRowView(title: "Add “\(newLabel)”", systemImage: "plus") {
              model.labelSearchSubmitted()
            }
          }
        }
      }
      .frame(height: 200)
    }
    .padding(12)
    .frame(width: 240)
    .foregroundStyle(Palette.ink)
  }
}

private struct LabelRowView: View {
  let title: String
  let systemImage: String?
  let onTapped: () -> Void

  @State
  private var isHovered = false

  private let shape = RoundedRectangle(cornerRadius: 6, style: .circular)

  var body: some View {
    Button(action: onTapped) {
      HStack(spacing: 6) {
        Image(systemName: systemImage ?? "checkmark")
          .font(.system(size: 11, weight: .semibold))
          .foregroundStyle(Palette.needsYou)
          .opacity(systemImage == nil ? 0 : 1)
          .frame(width: 16)
          .accessibilityHidden(true)
        Text(title)
          .lineLimit(1)
        Spacer(minLength: 0)
      }
      .font(.system(size: 13))
      .padding(.horizontal, 6)
      .frame(height: 26)
      .background(isHovered ? Palette.chip : .clear, in: shape)
      .contentShape(shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }
}
