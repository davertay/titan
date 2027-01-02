import SwiftUI
import WindowData

/// One window per draft. Open one with `openWindow(value:)` and a `NewCampaignWindowData`.
public struct NewCampaignScene: Scene {
  public init() {}

  public var body: some Scene {
    WindowGroup("New Campaign", for: NewCampaignWindowData.self) { $data in
      if data != nil {
        NewCampaignWindow()
      }
    }
    .defaultSize(width: 600, height: 560)
    .windowResizability(.contentSize)
    // Drafts aren't saved, so a restored window would be blank.
    .restorationBehavior(.disabled)
  }
}

private struct NewCampaignWindow: View {
  @State
  private var model = NewCampaignModel()

  var body: some View {
    NewCampaignView(model: model)
  }
}
