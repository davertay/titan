import Design
import Foundation
import Observation

public protocol DraftContent: Equatable, Sendable {
  var emoji: String { get set }
  var details: String { get set }
  var attachments: [URL] { get set }
  var labels: Set<String> { get set }
  var agent: AgentSettings { get set }
}

extension DraftContent {
  /// The first line of `details` with any text on it.
  public var summary: String? {
    details.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
  }
}

/// The behavior that every draft window shares.
@MainActor
public protocol DraftFormModel: AnyObject, Observable {
  associatedtype Draft: DraftContent

  var draft: Draft { get set }
  var isShowingEmojis: Bool { get set }
  var labelSearch: String { get set }
  var isShowingLabels: Bool { get set }
  var isChoosingAttachments: Bool { get set }
  var errorMessage: String? { get set }

  var emojiSet: EmojiSet { get }
  var savedLabels: [String] { get }
  var agentOptions: AgentOptions { get }

  /// A random emoji other than the draft's current one.
  func unusedEmoji() -> String
  func startButtonTapped()
}

extension DraftFormModel {
  /// Tells drafts apart in the Window menu.
  public var windowSubtitle: String { String((draft.summary ?? "").prefix(50)) }

  public var shouldConfirmClose: Bool { draft.summary != nil || !draft.attachments.isEmpty }

  public var chosenLabels: [String] { draft.labels.sorted(using: .localizedStandard) }

  public var matchingLabels: [String] {
    let all = Set(savedLabels).union(draft.labels).sorted(using: .localizedStandard)
    return trimmedLabelSearch.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(trimmedLabelSearch) }
  }

  /// The searched-for label, if it doesn't exist yet.
  public var newLabel: String? {
    guard !trimmedLabelSearch.isEmpty else { return nil }
    return exactlyMatchingLabel == nil ? trimmedLabelSearch : nil
  }

  private var exactlyMatchingLabel: String? {
    matchingLabels.first { $0 == trimmedLabelSearch }
      ?? matchingLabels.first { $0.localizedCaseInsensitiveCompare(trimmedLabelSearch) == .orderedSame }
  }

  private var trimmedLabelSearch: String { labelSearch.trimmingCharacters(in: .whitespaces) }

  public func emojiTapped() {
    // Releasing a long press also counts as a tap.
    guard !isShowingEmojis else { return }
    draft.emoji = unusedEmoji()
  }

  public func emojiLongPressed() {
    isShowingEmojis = true
  }

  public func emojiPicked(_ emoji: String) {
    draft.emoji = emoji
    isShowingEmojis = false
  }

  public func shuffleEmojiTapped() {
    draft.emoji = unusedEmoji()
  }

  public func labelsButtonTapped() {
    labelSearch = ""
    isShowingLabels = true
  }

  public func labelTapped(_ label: String) {
    draft.labels.formSymmetricDifference([label])
  }

  public func labelSearchSubmitted() {
    guard let label = exactlyMatchingLabel ?? newLabel else { return }
    labelTapped(label)
    labelSearch = ""
  }

  public func attachButtonTapped() {
    isChoosingAttachments = true
  }

  public func attachmentsChosen(_ result: Result<[URL], any Error>) {
    switch result {
    case .success(let urls):
      draft.attachments += urls.filter { !draft.attachments.contains($0) }
    case .failure(let error):
      errorMessage = error.localizedDescription
    }
  }

  public func removeAttachmentTapped(_ url: URL) {
    draft.attachments.removeAll { $0 == url }
  }

  public func resetAgentTapped() {
    draft.agent = agentOptions.defaultAgent
  }
}
