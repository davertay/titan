import Dependencies
import Design
import DraftForm
import Foundation
import Observation

@MainActor
@Observable
final class NewCampaignModel: DraftFormModel {
  var draft: CampaignDraft
  let options: CampaignOptions
  let emojiSet = EmojiSet.campaigns
  var isShowingEmojis = false
  var isShowingRepos = false
  var labelSearch = ""
  var isShowingLabels = false
  var isChoosingAttachments = false
  var errorMessage: String?

  @ObservationIgnored
  @Dependency(\.withRandomNumberGenerator)
  private var withRandomNumberGenerator

  init(options: CampaignOptions = .sample) {
    self.options = options
    draft = CampaignDraft(emoji: "", agent: options.agent.defaultAgent)
    draft.emoji = unusedEmoji()
  }

  var savedLabels: [String] { options.labels }
  var agentOptions: AgentOptions { options.agent }

  var reposTitle: String {
    draft.repoNames.isEmpty ? "None yet" : draft.repoNames.sorted(using: .localizedStandard).joined(separator: ", ")
  }

  var reposHint: String {
    switch draft.repoNames.count {
    case 0: "That’s fine for something brand new. Otherwise the agent will ask when it needs to look at code."
    case 1: "The agent reads the latest main in \(reposTitle). It can’t change anything."
    default: "The agent reads the latest main in each. It can’t change anything."
    }
  }

  func reposButtonTapped() {
    isShowingRepos = true
  }

  func repoTapped(_ name: String) {
    draft.repoNames.formSymmetricDifference([name])
  }

  func removeOriginTapped() {
    draft.origin = nil
  }

  func startButtonTapped() {}

  func unusedEmoji() -> String {
    let current = draft.emoji
    return withRandomNumberGenerator { emojiSet.random(avoiding: [current], using: &$0) }
  }
}
