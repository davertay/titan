#if DEBUG
  import Design
  import PreviewHarness
  import WorkflowCard
  import WorkflowDatabase

  extension PreviewScreen {
    /// Every screen that `make screenshot SCREEN=<id>` can open.
    @MainActor
    static let all: [PreviewScreen] = [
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
        EmojiSetView()
      },
    ]
  }
#endif
