import SwiftUI

/// A grid of every emoji in an `EmojiSet`, sized for a popover.
public struct EmojiPickerView: View {
  private let emojiSet: EmojiSet
  private let selection: String
  private let onPicked: (String) -> Void
  private let onShuffleTapped: () -> Void

  public init(
    emojiSet: EmojiSet,
    selection: String,
    onPicked: @escaping (String) -> Void,
    onShuffleTapped: @escaping () -> Void
  ) {
    self.emojiSet = emojiSet
    self.selection = selection
    self.onPicked = onPicked
    self.onShuffleTapped = onShuffleTapped
  }

  public var body: some View {
    VStack(spacing: 0) {
      HStack {
        Text(selection)
          .font(.system(size: 25))
        Spacer()
        Button("Shuffle", systemImage: "shuffle", action: onShuffleTapped)
      }
      .padding(12)
      Divider()
      ScrollViewReader { proxy in
        ScrollView {
          VStack(alignment: .leading, spacing: 14) {
            ForEach(emojiSet.groups) { group in
              VStack(alignment: .leading, spacing: 4) {
                Text(group.title)
                  .font(.system(size: 12, weight: .semibold))
                  .foregroundStyle(Palette.mute)
                  .accessibilityAddTraits(.isHeader)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(36), spacing: 2), count: 9), alignment: .leading, spacing: 2) {
                  ForEach(group.emojis, id: \.self) { emoji in
                    EmojiCellView(emoji: emoji, isSelected: emoji == selection) { onPicked(emoji) }
                  }
                }
              }
            }
          }
          .padding(12)
        }
        .onChange(of: selection, initial: true) {
          proxy.scrollTo(selection, anchor: .center)
        }
      }
    }
    .frame(width: 364, height: 360)
    .foregroundStyle(Palette.ink)
  }
}

private struct EmojiCellView: View {
  let emoji: String
  let isSelected: Bool
  let onTapped: () -> Void

  @State
  private var isHovered = false

  private let tile = RoundedRectangle(cornerRadius: 8, style: .circular)

  var body: some View {
    Button(action: onTapped) {
      Text(emoji)
        .font(.system(size: 24))
        .frame(width: 36, height: 36)
        .background(isHovered || isSelected ? Palette.chip : .clear, in: tile)
        .overlay {
          if isSelected {
            tile.strokeBorder(Palette.needsYou, lineWidth: 2)
          }
        }
        .contentShape(tile)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
    .accessibilityAddTraits(isSelected ? .isSelected : [])
  }
}

#if DEBUG
  /// A whole set at the size a card shows it, for spotting lookalikes.
  public struct EmojiSetView: View {
    private let emojiSet: EmojiSet

    public init(emojiSet: EmojiSet) {
      self.emojiSet = emojiSet
    }

    public var body: some View {
      VStack(alignment: .leading, spacing: 12) {
        ForEach(emojiSet.groups) { group in
          Text("\(group.title) (\(group.emojis.count))")
            .font(.headline)
          LazyVGrid(columns: Array(repeating: GridItem(.fixed(48), spacing: 6), count: 20), alignment: .leading, spacing: 6) {
            ForEach(group.emojis, id: \.self) { emoji in
              Text(emoji)
                .font(.system(size: 30))
                .frame(width: 48, height: 48)
                .background(Palette.panel, in: RoundedRectangle(cornerRadius: 12, style: .circular))
            }
          }
        }
      }
      .padding(20)
      .fixedSize()
      .foregroundStyle(Palette.ink)
      .background(Palette.background)
    }
  }

  #Preview("Picker") {
    @Previewable
    @State
    var selection = "🦊"
    EmojiPickerView(emojiSet: .workflows, selection: selection) {
      selection = $0
    } onShuffleTapped: {
      selection = EmojiSet.workflows.all.randomElement()!
    }
  }

  #Preview("Workflows") {
    EmojiSetView(emojiSet: .workflows)
  }

  #Preview("Campaigns") {
    EmojiSetView(emojiSet: .campaigns)
  }
#endif
