import Design
import Testing

@Suite
struct EmojiSetTests {
  private static let everything = EmojiSet.workflows.all + EmojiSet.campaigns.all

  @Test
  func everyEntryIsOneColorEmoji() {
    for emoji in Self.everything {
      let scalars = emoji.unicodeScalars
      #expect(emoji.count == 1)
      #expect(scalars.first!.properties.isEmojiPresentation || scalars.contains("\u{FE0F}"), "\(emoji)")
    }
  }

  @Test
  func nothingIsListedTwiceEvenAcrossSets() {
    #expect(Set(Self.everything).count == Self.everything.count)
  }

  @Test
  func randomAvoidsUsedEmojiUntilNoneAreLeft() {
    var generator = SystemRandomNumberGenerator()
    let emojis = EmojiSet.workflows
    let used = Set(emojis.all).subtracting(["🦊"])
    #expect(emojis.random(avoiding: used, using: &generator) == "🦊")
    #expect(emojis.all.contains(emojis.random(avoiding: Set(emojis.all), using: &generator)))
  }
}
