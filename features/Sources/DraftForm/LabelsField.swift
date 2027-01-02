import Design
import SwiftUI

public struct LabelsField<Model: DraftFormModel>: View {
  @Bindable
  private var model: Model

  public init(model: Model) {
    self.model = model
  }

  public var body: some View {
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

private struct LabelPickerView<Model: DraftFormModel>: View {
  @Bindable
  var model: Model

  var body: some View {
    VStack(alignment: .leading, spacing: 8) {
      TextField("Find or add a label", text: $model.labelSearch)
        .textFieldStyle(.roundedBorder)
        .onSubmit { model.labelSearchSubmitted() }
      ScrollView {
        VStack(spacing: 0) {
          ForEach(model.matchingLabels, id: \.self) { label in
            let isChosen = model.draft.labels.contains(label)
            PickerRowView(title: label, systemImage: isChosen ? "checkmark" : nil) {
              model.labelTapped(label)
            }
            .accessibilityAddTraits(isChosen ? .isSelected : [])
          }
          if let newLabel = model.newLabel {
            PickerRowView(title: "Add “\(newLabel)”", systemImage: "plus") {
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
