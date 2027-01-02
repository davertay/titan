/// Emoji that are colorful and easy to tell apart, for recognizing something at a glance.
///
/// Leave out lookalikes, and anything that could be mistaken for a status.
/// No emoji belongs to two sets, so the emoji alone tells a campaign from a workflow.
public struct EmojiSet: Sendable {
  public struct Group: Identifiable, Sendable {
    public let title: String
    public let emojis: [String]

    public var id: String { title }

    init(_ title: String, _ emojis: String) {
      self.title = title
      self.emojis = emojis.split(whereSeparator: \.isWhitespace).map(String.init)
    }
  }

  public static let workflows = EmojiSet(groups: [
    Group(
      "Animals",
      """
      🐶 🐱 🦊 🐻 🐼 🐨 🐯 🦁 🐮 🐷 🐸 🐵 🐹 🐰 🐺 🐴 🦄 🦓 🦒 🐘
      🐪 🦙 🦘 🦍 🦧 🦥 🦦 🦨 🦔 🐿️ 🦇 🐔 🐥 🦆 🦉 🦜 🦚 🦩 🦢 🦃
      🐧 🐢 🐍 🐊 🦖 🦕 🐳 🐬 🐠 🐡 🐙 🦑 🪼 🦀 🦐 🐌 🦋 🐝 🐞 🐛
      🦂
      """
    ),
    Group(
      "Food and drink",
      """
      🍎 🍊 🍋 🍌 🍉 🍇 🍓 🫐 🍒 🍍 🥥 🥝 🥑 🥦 🌽 🥕 🌶️ 🥐 🥨 🧀
      🍳 🥞 🍔 🍟 🍕 🌭 🌮 🍜 🍣 🍙 🍡 🍦 🍩 🍪 🎂 🧁 🍭 🍫 🍿 🍯
      🧋 🍹 🧃
      """
    ),
    Group(
      "Toys and tools",
      """
      🎈 🎁 🪅 🪆 🪁 🪀 🎲 🧩 🧸 🪄 🔮 🪩 🎨 🧵 🧶 🎸 🎺 🎷 🎻 🥁
      🪗 🎮 🕹️ 🎯 🎳 🎱 ⚽ 🏀 🏈 🎾 🏓 🥊 🛹 🛼 🤿 🏆 🎩 💎 🧲
      🔭 🔬 🧪 💡 🛟
      """
    ),
    Group(
      "Nature",
      """
      🌵 🌴 🌲 🪴 🍄 🌻 🌷 🌸 🍀 🍁 🪸 🐚 🌊 🌈 🌞 🌙 ⭐ 🌍 ⚡ 🔥
      ❄️ ⛄
      """
    ),
    Group(
      "Vehicles and places",
      """
      🚀 🛸 🚁 🚂 🚌 🚒 🚜 🏎️ 🛵 🚲 ⛵ 🛶 🎡 🎢 🎠 🎪 ⛺
      """
    ),
    Group("Characters", "🤖 👻 👾 👽 🎃 🐲 🧙 🧞 🥷 💩"),
  ])

  public static let campaigns = EmojiSet(groups: [
    Group("Landscapes", "🏔️ 🌋 🏜️ 🏝️ 🏞️ 🌄 🌌 🌉 🧊"),
    Group("Great works", "🏛️ 🏰 🏯 🗿 🗽 🗼 🏟️ 🏗️"),
    Group("Expeditions", "🧳 🗺️ 🪐 🛰️ 🚢 ⚓ 🏴‍☠️ 🦅 🦣"),
    Group("Quests", "⚔️ 🛡️ 🏹 👑 🐉 🏺 📜"),
  ])

  public let groups: [Group]

  public var all: [String] { groups.flatMap(\.emojis) }

  /// Repeats a used emoji only once every one is taken.
  public func random(avoiding used: Set<String> = [], using generator: inout some RandomNumberGenerator) -> String {
    let unused = all.filter { !used.contains($0) }
    return (unused.isEmpty ? all : unused).randomElement(using: &generator)!
  }
}
