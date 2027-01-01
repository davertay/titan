import Foundation
import Testing

@testable import UISupport

@MainActor
@Suite("SettingsTab")
struct SettingsTabTests {
    @Test func openingATabSelectsItThenOpensSettings() throws {
        let suite = "SettingsTabTests-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        var selectedWhenOpened: String?
        let open = OpenSettingsTabAction(defaults: defaults) {
            selectedWhenOpened = defaults.string(forKey: SettingsTab.storageKey)
        }

        open(.gitHub)

        #expect(selectedWhenOpened == "gitHub")
    }
}
