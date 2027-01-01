import Dependencies
import Design
import Foundation
import Observation
import SQLiteData
import WindowData
import WorkflowDatabase

@MainActor
@Observable
final class NewWorkflowModel {
  var draft: WorkflowDraft
  let options: DraftOptions
  var isShowingEmojis = false
  var labelSearch = ""
  var isShowingLabels = false
  var isChoosingAttachments = false
  var errorMessage: String?

  @ObservationIgnored
  @FetchAll(Repo.order(by: \.name))
  var repos: [Repo]
  @ObservationIgnored
  @FetchAll(WorkflowLabel.select(\.label).distinct().order(by: \.label))
  private var savedLabels: [String]
  @ObservationIgnored
  @FetchOne(Workflow.order { $0.number.desc() }.limit(1))
  private var newestWorkflow: Workflow?
  @ObservationIgnored
  @FetchAll(Workflow.where { $0.status.neq(Workflow.Status.done) }.select(\.emoji))
  private var unfinishedEmojis: [String]

  @ObservationIgnored
  @Dependency(\.withRandomNumberGenerator)
  private var withRandomNumberGenerator

  init(data: NewWorkflowWindowData, options: DraftOptions = DraftOptions()) {
    self.options = options
    draft = WorkflowDraft(emoji: "", kind: data.kind)
    draft.emoji = unusedEmoji()
    draft.baseBranch = options.branches.first
    draft.agent = options.defaultAgent
    draft.repoID = newestWorkflow?.repoID ?? repos.first?.id
  }

  /// Tells drafts apart in the Window menu.
  var windowSubtitle: String { String((draft.summary ?? "").prefix(50)) }

  var shouldConfirmClose: Bool { draft.summary != nil || !draft.attachments.isEmpty }

  var labelsTitle: String { draft.labels.isEmpty ? "None" : draft.labels.sorted(using: .localizedStandard).joined(separator: ", ") }

  var matchingLabels: [String] {
    let all = Set(savedLabels).union(draft.labels).sorted(using: .localizedStandard)
    return trimmedLabelSearch.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(trimmedLabelSearch) }
  }

  /// The searched-for label, if it doesn't exist yet.
  var newLabel: String? {
    guard !trimmedLabelSearch.isEmpty else { return nil }
    return exactlyMatchingLabel == nil ? trimmedLabelSearch : nil
  }

  private var exactlyMatchingLabel: String? {
    matchingLabels.first { $0 == trimmedLabelSearch }
      ?? matchingLabels.first { $0.localizedCaseInsensitiveCompare(trimmedLabelSearch) == .orderedSame }
  }

  private var trimmedLabelSearch: String { labelSearch.trimmingCharacters(in: .whitespaces) }

  func emojiTapped() {
    // Releasing a long press also counts as a tap.
    guard !isShowingEmojis else { return }
    draft.emoji = unusedEmoji()
  }

  func emojiLongPressed() {
    isShowingEmojis = true
  }

  func emojiPicked(_ emoji: String) {
    draft.emoji = emoji
    isShowingEmojis = false
  }

  func shuffleEmojiTapped() {
    draft.emoji = unusedEmoji()
  }

  func labelsButtonTapped() {
    labelSearch = ""
    isShowingLabels = true
  }

  func labelTapped(_ label: String) {
    draft.labels.formSymmetricDifference([label])
  }

  func labelSearchSubmitted() {
    guard let label = exactlyMatchingLabel ?? newLabel else { return }
    labelTapped(label)
    labelSearch = ""
  }

  func attachButtonTapped() {
    isChoosingAttachments = true
  }

  func attachmentsChosen(_ result: Result<[URL], any Error>) {
    switch result {
    case .success(let urls):
      draft.attachments += urls.filter { !draft.attachments.contains($0) }
    case .failure(let error):
      errorMessage = error.localizedDescription
    }
  }

  func removeAttachmentTapped(_ url: URL) {
    draft.attachments.removeAll { $0 == url }
  }

  func resetAgentTapped() {
    draft.agent = options.defaultAgent
  }

  func startButtonTapped() {}

  private func unusedEmoji() -> String {
    let used = Set(unfinishedEmojis + [draft.emoji])
    return withRandomNumberGenerator { EmojiSet.random(avoiding: used, using: &$0) }
  }
}
