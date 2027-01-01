import SwiftUI
import UISupport

/// The app's Settings screen, in tabs: the Agent profiles and each Phase's choice of one, and the GitHub
/// connection. Backed by ``AgentSettingsModel`` and ``GitHubSettingsModel``, one per tab, which load on
/// appear and persist on every edit. Open it on a given tab with `openSettingsTab`.
public struct SettingsView: View {
    @State private var agentModel: AgentSettingsModel
    @State private var gitHubModel: GitHubSettingsModel
    @AppStorage(SettingsTab.storageKey) private var tab: SettingsTab = .agents

    public init() {
        _agentModel = State(initialValue: AgentSettingsModel())
        _gitHubModel = State(initialValue: GitHubSettingsModel())
    }

#if DEBUG
    /// Injection point for previews, including HerculesApp's preview harness.
    public init(agentModel: AgentSettingsModel, gitHubModel: GitHubSettingsModel) {
        _agentModel = State(initialValue: agentModel)
        _gitHubModel = State(initialValue: gitHubModel)
    }
#endif

    public var body: some View {
        TabView(selection: $tab) {
            Tab("Agents", systemImage: "person.2", value: SettingsTab.agents) {
                AgentSettingsTab(model: agentModel)
            }
            Tab("GitHub", systemImage: "arrow.triangle.pull", value: SettingsTab.gitHub) {
                GitHubSettingsTab(model: gitHubModel)
            }
        }
        .frame(minWidth: 560, minHeight: 520)
        // A Settings window can't be resized by default, even with `.contentMinSize` on its scene.
        .windowResizeBehavior(.enabled)
        .onAppear {
            agentModel.load()
            gitHubModel.load()
        }
    }
}

#if DEBUG
#Preview("Agents tab") {
    SettingsView(agentModel: .preview(), gitHubModel: .preview())
        .defaultAppStorage(previewDefaults(tab: .agents))
}

#Preview("GitHub tab") {
    SettingsView(agentModel: .preview(), gitHubModel: .preview())
        .defaultAppStorage(previewDefaults(tab: .gitHub))
}

/// Defaults of the previews' own, open on `tab`, so a preview never writes the app's selected tab.
private func previewDefaults(tab: SettingsTab) -> UserDefaults {
    let defaults = UserDefaults(suiteName: "SettingsView.preview.\(tab.rawValue)")!
    defaults.set(tab.rawValue, forKey: SettingsTab.storageKey)
    return defaults
}
#endif
