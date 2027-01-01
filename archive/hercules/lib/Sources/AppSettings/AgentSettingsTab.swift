import SwiftUI

/// The Agent profiles, and each Phase's choice of one and of its model: a list of the profiles that
/// pushes each one's detail, and the Phase Setup.
struct AgentSettingsTab: View {
    @Bindable var model: AgentSettingsModel

    var body: some View {
        NavigationStack(path: $model.screens) {
            AgentProfileList(model: model)
                .navigationDestination(for: AgentSettingsScreen.self) { screen in
                    switch screen {
                    case .profile(let id):
                        AgentProfileDetail(id: id, model: model)
                    case .phaseSetup:
                        PhaseSetup(model: model)
                    }
                }
        }
        .sheet(item: $model.draft) { draft in
            AgentProfileEditor(draft: draft, commit: model.commitDraft)
        }
    }
}
