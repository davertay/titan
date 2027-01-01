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
  var isShowingEmojis = false
  var labelSearch = ""
  var isShowingLabels = false
  var isChoosingAttachments = false
  var errorMessage: String?
  private(set) var isStarted = false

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
  @Dependency(\.defaultDatabase)
  private var database
  @ObservationIgnored
  @Dependency(\.date.now)
  private var now
  @ObservationIgnored
  @Dependency(\.uuid)
  private var uuid
  @ObservationIgnored
  @Dependency(\.withRandomNumberGenerator)
  private var withRandomNumberGenerator

  init(data: NewWorkflowWindowData) {
    draft = WorkflowDraft(emoji: "", kind: data.kind)
    draft.emoji = unusedEmoji()
    draft.repoID = newestWorkflow?.repoID ?? repos.first?.id
  }

  /// Tells drafts apart in the Window menu.
  var windowSubtitle: String { String((draft.summary ?? "").prefix(50)) }

  var canStart: Bool { !isStarted && repos.contains { $0.id == draft.repoID } }

  var shouldConfirmClose: Bool { !isStarted && (draft.summary != nil || !draft.attachments.isEmpty) }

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
    draft.agent = AgentSettings()
  }

  func startButtonTapped(openWindow: (DesignerWindowData) -> Void, dismiss: () -> Void) {
    guard canStart, let repoID = draft.repoID else { return }
    do {
      let workflowID = try createWorkflow(repoID: repoID)
      isStarted = true
      openWindow(DesignerWindowData(workflowID: workflowID))
      dismiss()
    } catch {
      errorMessage = error.localizedDescription
    }
  }

  private func unusedEmoji() -> String {
    let used = Set(unfinishedEmojis + [draft.emoji])
    return withRandomNumberGenerator { EmojiSet.random(avoiding: used, using: &$0) }
  }

  private func createWorkflow(repoID: Repo.ID) throws -> Workflow.ID {
    let id = uuid()
    try database.write { [draft, now] db in
      let lastNumber = try Workflow.order { $0.number.desc() }.fetchOne(db)?.number ?? 0
      let workflow = Workflow(
        id: id,
        number: lastNumber + 1,
        emoji: draft.emoji,
        title: draft.summary ?? "Untitled",
        repoID: repoID,
        kind: draft.kind,
        status: .running,
        phase: .design,
        nowLine: "Designing: waiting for the agent",
        spend: 0,
        turns: 0,
        host: "Laptop",
        updatedAt: now
      )
      try Workflow.insert { workflow }.execute(db)
      for label in draft.labels {
        try WorkflowLabel.insert { WorkflowLabel(workflowID: id, label: label) }.execute(db)
      }
    }
    return id
  }
}
