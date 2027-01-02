#if DEBUG
  import CampaignDashboard
  import Design
  import NewCampaign
  import PreviewHarness
  import WorkflowCard
  import WorkflowDatabase

  extension PreviewScreen {
    /// Every screen that `make screenshot SCREEN=<id>` can open.
    @MainActor
    static let all: [PreviewScreen] =
      [
        PreviewScreen("dashboard", seed: { try $0.seedDatabaseForPreviews() }) {
          AppContentView(model: AppModel())
        },
        PreviewScreen("dashboard-empty") {
          AppContentView(model: AppModel())
        },
        PreviewScreen("cards") {
          WorkflowCardVariantsView()
        },
        PreviewScreen("emoji") {
          EmojiSetView(emojiSet: .workflows)
        },
        PreviewScreen("emoji-campaigns") {
          EmojiSetView(emojiSet: .campaigns)
        },
        PreviewScreen("campaigns") {
          CampaignDashboardView(model: CampaignDashboardModel())
        },
        PreviewScreen("campaigns-empty") {
          CampaignDashboardView(model: CampaignDashboardModel(campaigns: []))
        },
      ]
      + NewCampaignPreviewView.Example.allCases.map { example in
        PreviewScreen("new-campaign-\(example.rawValue)") {
          NewCampaignPreviewView(example)
        }
      }
  }
#endif
