#if DEBUG
  import PreviewHarness

  extension PreviewScreen {
    /// Every screen that `make screenshot SCREEN=<id>` can open.
    @MainActor
    static let all: [PreviewScreen] = [
      PreviewScreen("app") {
        AppContentView(model: AppModel())
      }
    ]
  }
#endif
