import Dependencies
import Design
import DraftForm
import Testing

@testable import NewCampaign

@MainActor
@Suite
struct NewCampaignModelTests {
  @Test
  func emojiComeFromTheCampaignSet() {
    let model = makeModel()
    let first = model.draft.emoji
    #expect(EmojiSet.campaigns.all.contains(first))
    model.emojiTapped()
    #expect(model.draft.emoji != first)
    #expect(EmojiSet.campaigns.all.contains(model.draft.emoji))
  }

  @Test
  func anyNumberOfReposCanBeChosen() {
    let model = makeModel()
    #expect(model.reposTitle == "None yet")
    model.repoTapped("web")
    #expect(model.reposHint.contains("latest main in web."))
    model.repoTapped("api")
    #expect(model.reposTitle == "api, web")
    #expect(model.reposHint.contains("latest main in each."))
    model.repoTapped("web")
    model.repoTapped("api")
    #expect(model.draft.repoNames.isEmpty)
  }

  @Test
  func draftsStartWithTheDefaultAgentAndNothingToLose() {
    let model = makeModel()
    #expect(model.draft.agent == model.options.agent.defaultAgent)
    #expect(!model.shouldConfirmClose)
  }

  @Test
  func removingTheOriginKeepsTheText() {
    let model = makeModel()
    model.draft.details = "Teams"
    model.draft.origin = OriginWorkflow(number: 3, title: "Offline sync", scope: "offline sync", decisions: 6)
    model.removeOriginTapped()
    #expect(model.draft.origin == nil)
    #expect(model.draft.details == "Teams")
  }

  private func makeModel() -> NewCampaignModel {
    withDependencies {
      $0.withRandomNumberGenerator = WithRandomNumberGenerator(SystemRandomNumberGenerator())
    } operation: {
      NewCampaignModel(options: CampaignOptions(repoNames: ["api", "web"], agent: .sample))
    }
  }
}
