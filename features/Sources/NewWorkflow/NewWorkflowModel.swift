import Dependencies
import Design
import DraftForm
import Foundation
import Observation
import SQLiteData
import WindowData
import WorkflowDatabase

@MainActor
@Observable
final class NewWorkflowModel: DraftFormModel {
  var draft: WorkflowDraft
  let options: DraftOptions
  let emojiSet = EmojiSet.workflows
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
  private var workflowLabels: [String]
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
    draft.agent = options.agent.defaultAgent
    draft.repoID = newestWorkflow?.repoID ?? repos.first?.id
  }

  var savedLabels: [String] { workflowLabels }
  var agentOptions: AgentOptions { options.agent }

  func startButtonTapped() {}

  func unusedEmoji() -> String {
    let used = Set(unfinishedEmojis + [draft.emoji])
    return withRandomNumberGenerator { emojiSet.random(avoiding: used, using: &$0) }
  }
}
