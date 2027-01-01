import SwiftUI

/// Each Agent profile with its connection status, and the Phase Setup.
struct AgentProfileList: View {
    let model: AgentSettingsModel

    var body: some View {
        Form {
            Section {
                ForEach(model.profiles) { profile in
                    NavigationLink(value: AgentSettingsScreen.profile(profile.id)) {
                        HStack {
                            Text(profile.name)
                            Spacer()
                            AgentProfileStatus(profile: profile, connect: model.connects[profile.id])
                        }
                    }
                }
                Button("Add Profile") {
                    model.addProfile()
                }
            } header: {
                Text("Agent Profiles")
            } footer: {
                Text("Hercules starts ACP agents but doesn't install them. Connect a profile before choosing it for a Phase.")
                    .foregroundStyle(.secondary)
            }

            Section {
                NavigationLink(value: AgentSettingsScreen.phaseSetup) {
                    LabeledContent("Phase Setup", value: model.phaseSetupSummary)
                }
                .disabled(!model.canSetUpPhases)
            } footer: {
                if !model.canSetUpPhases {
                    Text("Connect an agent first")
                        .foregroundStyle(.secondary)
                }
            }
        }
        .formStyle(.grouped)
    }
}

#if DEBUG
#Preview("Profiles") {
    NavigationStack {
        AgentProfileList(model: .preview())
    }
    .frame(minWidth: 560, minHeight: 520)
}

#Preview("Nothing connected") {
    NavigationStack {
        AgentProfileList(model: .preview(connectsClaude: false))
    }
    .frame(minWidth: 560, minHeight: 520)
}
#endif
