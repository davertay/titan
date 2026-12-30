#if DEBUG
  import PreviewHarness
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
    ]
  }
#endif
