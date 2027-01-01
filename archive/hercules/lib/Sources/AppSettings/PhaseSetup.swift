import Agent
import SwiftUI

/// The choice of Agent profile and of its model for all Phases, or, with "Advanced" on, for each one.
struct PhaseSetup: View {
    let model: AgentSettingsModel

    var body: some View {
        AgentSettingsScreenContainer(title: "Phase Setup", model: model) {
            Form {
                Section {
                    Toggle(isOn: Binding(
                        get: { !model.usesAllPhasesChoice },
                        set: { model.useAllPhasesChoice(!$0) }
                    )) {
                        Text("Configure each phase independently")
                    }
                } footer: {
                    Text("Only connected profiles can be chosen. Connecting a profile lists the Effort and Fast mode each model offers. To run on a model the agent doesn't list, pin it through the profile's own arguments or environment.")
                        .foregroundStyle(.secondary)
                }
                if model.usesAllPhasesChoice {
                    PhaseAgentSection(target: .allPhases, title: "All Phases", model: model)
                } else {
                    ForEach(AppConfig.choosablePhases, id: \.self) { kind in
                        PhaseAgentSection(target: .phase(kind), title: kind.title, model: model)
                    }
                }
            }
            .formStyle(.grouped)
        }
    }
}

/// The choice of Agent profile for all Phases or one Phase, then of the model it runs on: "Agent default",
/// which names the model the agent starts on, or one of the models connecting the profile found. Then the
/// Effort and Fast mode, each when the model offers it. A chosen profile that has since disconnected stays
/// chosen, under a warning that offers to update its connection.
private struct PhaseAgentSection: View {
    let target: PhaseAgentTarget
    let title: String
    let model: AgentSettingsModel

    var body: some View {
        let options = model.modelOptions(for: target)
        // Each is shown while the profile is disconnected, and hidden once connecting has found the model
        // doesn't offer it.
        let showsEffort = options == nil || options?.effort != nil
        let showsFastMode = options == nil || options?.fastMode != nil
        Section(title) {
            Picker("Agent", selection: Binding(
                get: { model.agentProfileID(for: target) },
                set: { if let id = $0 { model.chooseAgentProfile(id, for: target) } }
            )) {
                ForEach(model.selectableProfiles) { profile in
                    Text(profile.name).tag(AgentProfile.ID?.some(profile.id))
                }
                if let disconnected = model.disconnectedProfile(for: target) {
                    Text("\(disconnected.name) (disconnected)").tag(AgentProfile.ID?.some(disconnected.id))
                }
            }
            if let disconnected = model.disconnectedProfile(for: target) {
                DisconnectedProfileWarning(profile: disconnected, model: model)
            }
            optionPicker(
                "Model",
                choices: model.models(for: target),
                selection: Binding(
                    get: { model.model(for: target) },
                    set: { model.chooseModel($0, for: target) }
                )
            )
            if showsEffort {
                optionPicker(
                    "Effort",
                    choices: options?.effort,
                    selection: Binding(
                        get: { model.effort(for: target) },
                        set: { model.chooseEffort($0, for: target) }
                    )
                )
            }
            if showsFastMode {
                optionPicker(
                    "Fast mode",
                    choices: options?.fastMode,
                    selection: Binding(
                        get: { model.fastMode(for: target) },
                        set: { model.chooseFastMode($0, for: target) }
                    )
                )
            }
        }
    }

    /// The model, or one of its options such as its Effort: "Agent default", which names the value the
    /// agent starts on, or one of the values connecting the profile found, as the agent names them. Always
    /// offers "Agent default", and the saved value, as it is, while the profile is disconnected.
    private func optionPicker(
        _ title: String,
        choices: ConfigChoices?,
        selection: Binding<String?>
    ) -> some View {
        Picker(title, selection: selection) {
            Text(choices?.defaultChoice.map { "Agent default (\($0.name))" } ?? "Agent default")
                .tag(String?.none)
            ForEach(choices?.choices ?? [], id: \.value) { choice in
                Text(choice.name)
                    .help(choice.description ?? "")
                    .tag(String?.some(choice.value))
            }
            if choices == nil, let saved = selection.wrappedValue {
                Text(saved).tag(String?.some(saved))
            }
        }
    }
}

/// Says a chosen profile is disconnected, and updates its connection on the spot.
private struct DisconnectedProfileWarning: View {
    let profile: AgentProfile
    let model: AgentSettingsModel

    var body: some View {
        HStack(spacing: 4) {
            Label("\(profile.name) is disconnected —", systemImage: "exclamationmark.triangle.fill")
                .foregroundStyle(.orange)
            if model.connects[profile.id] == .running {
                ProgressView()
                    .controlSize(.mini)
            } else {
                Button("Update Connection") {
                    Task { await model.connectProfile(profile) }
                }
                .buttonStyle(.link)
            }
        }
        .font(.caption)
    }
}

#if DEBUG
#Preview("All Phases") {
    PhaseSetup(model: .preview())
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Per Phase") {
    PhaseSetup(model: .preview(usesAllPhasesChoice: false))
        .frame(minWidth: 560, minHeight: 520)
}

#Preview("Chosen profile disconnected") {
    PhaseSetup(model: .preview(allPhasesProfile: AgentProfile.codexACP.id))
        .frame(minWidth: 560, minHeight: 520)
}
#endif
