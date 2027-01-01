import SwiftUI

/// A tab of the app's Settings window.
public enum SettingsTab: String, CaseIterable, Sendable {
    case agents
    case gitHub

    /// The `UserDefaults` key Settings keeps its selected tab under. Writing it switches a Settings
    /// window that is already open, too.
    public static let storageKey = "settings.selectedTab"
}

/// Opens the Settings window on a given tab, from anywhere in the app:
///
/// ```swift
/// @Environment(\.openSettingsTab) private var openSettingsTab
/// ...
/// openSettingsTab(.gitHub)
/// ```
public struct OpenSettingsTabAction {
    let defaults: UserDefaults
    let openSettings: @MainActor () -> Void

    @MainActor
    public func callAsFunction(_ tab: SettingsTab) {
        defaults.set(tab.rawValue, forKey: SettingsTab.storageKey)
        openSettings()
    }
}

extension EnvironmentValues {
    public var openSettingsTab: OpenSettingsTabAction {
        let openSettings = openSettings
        return OpenSettingsTabAction(defaults: .standard, openSettings: { openSettings() })
    }
}
