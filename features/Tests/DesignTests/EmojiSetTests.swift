import Design
import Testing

@Suite
struct EmojiSetTests {
  @Test
  func everyEntryIsOneColorEmoji() {
    for emoji in EmojiSet.all {
      let scalars = emoji.unicodeScalars
      #expect(emoji.count == 1)
      #expect(scalars.first!.properties.isEmojiPresentation || scalars.contains("\u{FE0F}"), "\(emoji)")
    }
  }

  @Test
  func nothingIsListedTwice() {
    #expect(Set(EmojiSet.all).count == EmojiSet.all.count)
  }

  @Test
  func randomAvoidsUsedEmojiUntilNoneAreLeft() {
    var generator = SystemRandomNumberGenerator()
    let used = Set(EmojiSet.all).subtracting(["🦊"])
    #expect(EmojiSet.random(avoiding: used, using: &generator) == "🦊")
    #expect(EmojiSet.all.contains(EmojiSet.random(avoiding: Set(EmojiSet.all), using: &generator)))
  }
}
