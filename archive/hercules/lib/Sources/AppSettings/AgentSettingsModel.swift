import Agent
import Dependencies
import Foundation
import Observation
import Store

/// Backs the Agents tab of ``SettingsView``. Loads the persisted ``AppConfig`` on appear and writes it
/// back through ``AppConfigClient`` on every visible mutation, so the on-disk config always reflects what
/// the user sees. It owns the fields ``AppConfig/replaceAgentSettings(with:)`` names; the rest belong to
/// the other tabs.
@MainActor
@Observable
public final class AgentSettingsModel {
    /// The Agent profiles, and what each Phase runs with, as persisted. Its other fields are ignored: the
    /// other tabs own them.
    private var agentSettings = AppConfig(agentProfiles: [])
    /// The Agent profiles, in display order.
    var profiles: [AgentProfile] { agentSettings.agentProfiles }
    /// Each profile's latest connect this session. Cleared when the profile's launch changes.
    private(set) var connects: [AgentProfile.ID: ProfileConnect] = [:]
    /// The draft the editor opens on, or `nil` when the editor is closed. The editor edits its own copy
    /// and hands it back through ``commitDraft(_:)``.
    var draft: AgentProfileDraft?
    /// The screens pushed onto the Agents tab's list of profiles; empty shows the list.
    var screens: [AgentSettingsScreen] = []

    @ObservationIgnored
    @Dependency(\.appConfigClient) private var appConfigClient
    @ObservationIgnored
    @Dependency(\.agentProfileConnector) private var agentProfileConnector

    public init() {}

    /// Populates the fields from the persisted config. First open with no file yields empty defaults.
    func load() {
        agentSettings = appConfigClient.load()
    }

    /// Writes the current visible state back through ``AppConfigClient``: only the Agents tab's fields,
    /// keeping the rest as saved. Called on every mutation; swallows write errors, matching the tolerant
    /// read path.
    func save() {
        try? appConfigClient.update { [agentSettings] config in
            config.replaceAgentSettings(with: agentSettings)
        }
    }

    // MARK: - Agent profiles

    /// Opens the editor on a blank profile.
    func addProfile() {
        draft = AgentProfileDraft()
    }

    /// Opens the editor on `profile`.
    func editProfile(_ profile: AgentProfile) {
        draft = AgentProfileDraft(profile)
    }

    /// Saves `draft` as a new profile or over the one it edits, then closes the editor. Changing how the
    /// profile starts disconnects it. A new profile's detail is shown.
    func commitDraft(_ draft: AgentProfileDraft) {
        guard draft.canCommit else { return }
        if let index = profiles.firstIndex(where: { $0.id == draft.id }) {
            let launch = profiles[index].launch
            draft.apply(to: &agentSettings.agentProfiles[index])
            if profiles[index].launch != launch { connects[draft.id] = nil }
        } else {
            var profile = AgentProfile(id: draft.id, name: "", command: "")
            draft.apply(to: &profile)
            agentSettings.agentProfiles.append(profile)
            screens = [.profile(profile.id)]
        }
        self.draft = nil
        save()
    }

    /// Removes the profile, and moves each choice of it to another connected profile on "Agent default",
    /// or leaves it without a profile when none is left. Leaves its detail for the list of profiles.
    func deleteProfile(_ profile: AgentProfile) {
        agentSettings.removeAgentProfile(profile.id)
        connects[profile.id] = nil
        screens.removeAll { $0 == .profile(profile.id) }
        save()
    }

    /// Connects the profile, or updates its connection, and records the outcome: a pass connects it with
    /// the models and per-model options it found, and a failure disconnects it. An outcome for a launch
    /// the profile no longer has is dropped. A profile that connects puts each of its choices back on
    /// "Agent default" for a value the agent no longer offers, and gives itself to each choice in use that
    /// has no profile yet, so Phase Setup opens ready; one already chosen is never replaced.
    func connectProfile(_ profile: AgentProfile) async {
        let launch = profile.launch
        connects[profile.id] = .running
        let result = await agentProfileConnector.run(launch)
        guard let index = profiles.firstIndex(where: { $0.id == profile.id }), profiles[index].launch == launch else {
            return
        }
        connects[profile.id] = .finished(result)
        agentSettings.agentProfiles[index].recordConnect(of: launch, result: result)
        if profiles[index].isConnected {
            agentSettings.pruneChoices(of: profile.id)
            agentSettings.assignAgentProfile(profile.id)
        }
        save()
    }

    /// Whether and how `profile`'s login hint shows: hidden while it is connected, as the fix under "Not
    /// logged in" while the agent says it isn't, beside the failure after any other failed connect, and
    /// otherwise as quiet help under Connect Agent. The hint is the profile's own, or the generic one when
    /// it has none.
    func loginHint(for profile: AgentProfile) -> LoginHint? {
        guard !profile.isConnected else { return nil }
        let hint = profile.loginHint ?? AgentProfile.genericLoginHint
        if profile.connection == .disconnected(.notLoggedIn) {
            return .notLoggedIn(hint)
        }
        if case .finished(let result) = connects[profile.id], !result.isPassed {
            return .withFailure(hint)
        }
        return .beforeConnecting(hint)
    }

    /// The profiles a Phase can be given: only connected ones.
    var selectableProfiles: [AgentProfile] {
        profiles.filter(\.isConnected)
    }

    /// Whether Phase Setup can be opened: only once a profile is connected, so it always has one to offer.
    var canSetUpPhases: Bool {
        !selectableProfiles.isEmpty
    }

    /// Whether every Phase runs with one choice, rather than each with its own. On by default.
    var usesAllPhasesChoice: Bool {
        agentSettings.usesAllPhasesAgentChoice
    }

    /// Turns the choice for all Phases on or off. Turning it off starts each Phase that has no choice of
    /// its own on a copy of it; turning it on keeps each Phase's choice for the next time it is off.
    func useAllPhasesChoice(_ isOn: Bool) {
        agentSettings.useAllPhasesAgentChoice(isOn)
        save()
    }

    /// What Phase Setup amounts to, as its row on the list of profiles says: "All Phases", with the
    /// profile and model they run on once a profile is chosen, or "Per Phase".
    var phaseSetupSummary: String {
        guard usesAllPhasesChoice else { return "Per Phase" }
        guard let profile = chosenProfile(for: .allPhases) else { return "All Phases" }
        let model = self.model(for: .allPhases).map { value in
            profile.models?.choices.first { $0.value == value }?.name ?? value
        }
        return ["All Phases", profile.name, model ?? "Agent default"].joined(separator: " · ")
    }

    /// The profile `target` runs with, connected or not, or `nil` when it has none.
    func agentProfileID(for target: PhaseAgentTarget) -> AgentProfile.ID? {
        chosenProfile(for: target)?.id
    }

    /// The profile chosen for `target` when it is disconnected, or `nil`. The choice is kept, so updating
    /// the profile's connection puts the target back to work without choosing again.
    func disconnectedProfile(for target: PhaseAgentTarget) -> AgentProfile? {
        chosenProfile(for: target).flatMap { $0.isConnected ? nil : $0 }
    }

    /// The profile chosen for `target`, provided it exists.
    private func chosenProfile(for target: PhaseAgentTarget) -> AgentProfile? {
        let id = agentSettings.choice(for: target).profile
        return profiles.first { $0.id == id }
    }

    /// The profile chosen for `target`, provided it exists and is connected.
    private func connectedProfile(for target: PhaseAgentTarget) -> AgentProfile? {
        chosenProfile(for: target).flatMap { $0.isConnected ? $0 : nil }
    }

    /// Chooses the profile `target` runs with. A disconnected profile can't be chosen. A different profile
    /// puts the target back on "Agent default": a model, Effort or Fast mode value belongs to one agent.
    func chooseAgentProfile(_ id: AgentProfile.ID, for target: PhaseAgentTarget) {
        guard selectableProfiles.contains(where: { $0.id == id }) else { return }
        agentSettings.chooseAgentProfile(id, for: target)
        save()
    }

    /// The models `target` can be put on: those connecting its profile found. `nil` when it has no
    /// connected profile.
    func models(for target: PhaseAgentTarget) -> ConfigChoices? {
        connectedProfile(for: target)?.models
    }

    /// The model `target` runs on, or `nil` for "Agent default".
    func model(for target: PhaseAgentTarget) -> String? {
        agentSettings.choice(for: target).model
    }

    /// Chooses the model `target` runs on, or "Agent default" with `nil`. Only a model connecting its
    /// profile found can be chosen. The target keeps its Effort and Fast mode only while the new model
    /// offers them too.
    func chooseModel(_ value: String?, for target: PhaseAgentTarget) {
        if let value, models(for: target)?.offers(value) != true { return }
        agentSettings.chooseModel(value, for: target)
        save()
    }

    /// The Effort and Fast mode options connecting `target`'s profile found on its model, or on the
    /// agent's default model when it is on "Agent default". `nil` when it has no connected profile.
    func modelOptions(for target: PhaseAgentTarget) -> ModelOptions? {
        connectedProfile(for: target)?.modelOptions?.options(on: model(for: target))
    }

    /// The Effort `target` runs with, or `nil` for "Agent default".
    func effort(for target: PhaseAgentTarget) -> String? {
        agentSettings.choice(for: target).effort
    }

    /// Chooses the Effort `target` runs with, or "Agent default" with `nil`. Only a value connecting its
    /// profile found on its model can be chosen.
    func chooseEffort(_ value: String?, for target: PhaseAgentTarget) {
        if let value, modelOptions(for: target)?.effort?.offers(value) != true { return }
        agentSettings.chooseEffort(value, for: target)
        save()
    }

    /// The Fast mode `target` runs with, or `nil` for "Agent default".
    func fastMode(for target: PhaseAgentTarget) -> String? {
        agentSettings.choice(for: target).fastMode
    }

    /// Chooses the Fast mode `target` runs with, or "Agent default" with `nil`. Only a value connecting its
    /// profile found on its model can be chosen.
    func chooseFastMode(_ value: String?, for target: PhaseAgentTarget) {
        if let value, modelOptions(for: target)?.fastMode?.offers(value) != true { return }
        agentSettings.chooseFastMode(value, for: target)
        save()
    }
}

#if DEBUG
extension AgentSettingsModel {
    /// A loaded model for previews, over an in-memory config of Agent profiles: Claude connected and chosen
    /// for all Phases on Opus, and for Design and Execute, each on a model, for when "Use for all Phases"
    /// is off; Codex disconnected because it isn't logged in; and OpenCode and Grok never connected. Opens
    /// on the list of profiles, or on `screen` pushed onto it. `connectsClaude` off leaves no profile
    /// connected, so Phase Setup can't be opened; `allPhasesProfile` chooses another profile for all
    /// Phases, on "Agent default". Connecting a profile goes through `connector`; reach a connect by
    /// calling ``connectProfile(_:)`` on the model.
    public static func preview(
        screen: AgentSettingsScreen? = nil,
        usesAllPhasesChoice: Bool = true,
        connectsClaude: Bool = true,
        allPhasesProfile: AgentProfile.ID? = nil,
        connector: AgentProfileConnector = .previewValue
    ) -> AgentSettingsModel {
        var claude = AgentProfile.claudeAgentACP
        let models = ConfigChoices(
            choices: [
                .init(value: "default", name: "Default (recommended)"),
                .init(value: "opus", name: "Opus 5.5"),
                .init(value: "claude-fable-5-1[1m]", name: "Fable 5.1", description: "Requires usage credits"),
                .init(value: "sonnet", name: "Sonnet 5"),
                .init(value: "haiku", name: "Haiku 4.5"),
            ],
            defaultValue: "opus"
        )
        if connectsClaude {
            claude.recordConnect(of: claude.launch, result: .passed(models: models))
        }
        var codex = AgentProfile.codexACP
        codex.disconnect(.notLoggedIn)
        let appConfigClient = AppConfigClient.previewValue
        try? appConfigClient.save(AppConfig(
            agentProfiles: [claude, codex, .openCode, .grok],
            allPhasesAgentChoice: allPhasesProfile.map { PhaseAgentChoice(profile: $0) }
                ?? PhaseAgentChoice(profile: connectsClaude ? claude.id : nil, model: connectsClaude ? "opus" : nil),
            usesAllPhasesAgentChoice: usesAllPhasesChoice,
            phaseAgentChoices: [
                .design: PhaseAgentChoice(profile: claude.id, model: "opus"),
                // Execute's model is one connecting no longer finds, so its row is flagged.
                .execute: PhaseAgentChoice(profile: claude.id, model: "claude-opus-4-1"),
            ]
        ))
        let model = withDependencies {
            $0.appConfigClient = appConfigClient
            $0.agentProfileConnector = connector
        } operation: {
            AgentSettingsModel()
        }
        model.load()
        model.screens = screen.map { [$0] } ?? []
        return model
    }
}
#endif
