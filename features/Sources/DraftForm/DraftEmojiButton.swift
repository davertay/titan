import Design
import SwiftUI

public struct DraftEmojiButton<Model: DraftFormModel>: View {
  @Bindable
  private var model: Model

  @State
  private var isHovered = false

  public init(model: Model) {
    self.model = model
  }

  public var body: some View {
    Button {
      model.emojiTapped()
    } label: {
      Text(model.draft.emoji)
        .font(.system(size: 30))
        .frame(width: 48, height: 48)
        .background {
          RoundedRectangle(cornerRadius: 12, style: .circular)
            .fill(Palette.chip)
            .strokeBorder(isHovered ? Palette.mute : Palette.line)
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
    .onHover { isHovered = $0 }
    .popover(isPresented: $model.isShowingEmojis, arrowEdge: .bottom) {
      EmojiPickerView(emojiSet: model.emojiSet, selection: model.draft.emoji) {
        model.emojiPicked($0)
      } onShuffleTapped: {
        model.shuffleEmojiTapped()
      }
    }
  }
}
