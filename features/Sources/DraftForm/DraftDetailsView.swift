import Design
import SwiftUI

public struct DraftDetailsView<Model: DraftFormModel>: View {
  @Bindable
  private var model: Model
  private let title: String
  private let placeholder: String

  @FocusState
  private var isFocused: Bool

  private let shape = RoundedRectangle(cornerRadius: 10, style: .circular)

  public init(model: Model, title: String, placeholder: String) {
    self.model = model
    self.title = title
    self.placeholder = placeholder
  }

  public var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      FieldTitleView(title: title, isOptional: true)
      VStack(alignment: .leading, spacing: 0) {
        TextEditor(text: $model.draft.details)
          .font(.system(size: 15))
          .scrollContentBackground(.hidden)
          .focused($isFocused)
          .accessibilityLabel(title)
          .overlay(alignment: .topLeading) {
            if model.draft.details.isEmpty {
              Text(placeholder)
                .font(.system(size: 15))
                .foregroundStyle(Palette.mute)
                .padding(.leading, 5)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
            }
          }
          .frame(minHeight: 90)
          .padding(EdgeInsets(top: 11, leading: 8, bottom: 4, trailing: 8))
        attachments
      }
      .overlay {
        shape.strokeBorder(isFocused ? Palette.needsYou : Palette.line)
      }
    }
    .onAppear {
      // Focus set while the click that opened the window is still being handled is ignored.
      DispatchQueue.main.async { isFocused = true }
    }
    .fileImporter(
      isPresented: $model.isChoosingAttachments,
      allowedContentTypes: [.item],
      allowsMultipleSelection: true
    ) {
      model.attachmentsChosen($0)
    }
  }

  private var attachments: some View {
    ScrollView(.horizontal) {
      HStack(spacing: 6) {
        ForEach(model.draft.attachments, id: \.self) { url in
          HStack(spacing: 7) {
            Text(url.lastPathComponent)
            Button("Remove \(url.lastPathComponent)", systemImage: "xmark") {
              model.removeAttachmentTapped(url)
            }
            .labelStyle(.iconOnly)
            .buttonStyle(.plain)
            .foregroundStyle(Palette.mute)
          }
          .padding(.horizontal, 10)
          .frame(height: 28)
          .background(Palette.chip, in: RoundedRectangle(cornerRadius: 7, style: .circular))
        }
        Button("Attach a file", systemImage: "paperclip") {
          model.attachButtonTapped()
        }
        .buttonStyle(.plain)
        .foregroundStyle(Palette.mute)
        .padding(.horizontal, 6)
        .frame(height: 28)
      }
      .font(.system(size: 13))
      .padding(EdgeInsets(top: 4, leading: 8, bottom: 8, trailing: 8))
    }
    .scrollIndicators(.never)
  }
}
