import SwiftUI
import Testing

@testable import PreviewHarness

@MainActor
@Suite
struct PreviewLaunchTests {
  let screens = [
    PreviewScreen("settings") { Text("Settings") },
    PreviewScreen("design") { Text("Design") },
  ]

  @Test(arguments: [[:], [PreviewLaunch.environmentKey: ""]])
  func launchesNormallyWhenNoScreenIsRequested(environment: [String: String]) throws {
    let screen = try PreviewLaunch.resolve(environment: environment, screens: screens)
    #expect(screen == nil)
  }

  @Test
  func findsRequestedScreen() throws {
    let screen = try PreviewLaunch.resolve(environment: [PreviewLaunch.environmentKey: "design"], screens: screens)
    #expect(screen?.id == "design")
  }

  @Test
  func unknownScreenListsAvailableScreens() {
    let error = #expect(throws: UnknownScreen.self) {
      try PreviewLaunch.resolve(environment: [PreviewLaunch.environmentKey: "nope"], screens: screens)
    }
    #expect(error?.description == "Unknown screen 'nope'. Available screens: design, settings")
  }
}
