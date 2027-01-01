import Foundation
import Store

/// The persisted, global app configuration backing `~/.hercules/config.json`.
///
/// Decoding is tolerant: a missing key falls back to its default, a key this build doesn't know is
/// ignored, and so is a profile that doesn't decode. A config without an `agentProfiles` key starts with
/// the ready-made profiles.
public struct AppConfig: Codable, Equatable, Sendable {
    /// The Agent profiles, in display order.
    public var agentProfiles: [AgentProfile]
    /// What every Phase runs with while ``usesAllPhasesAgentChoice`` is on. Changed through the same
    /// mutators as a Phase's own choice, with ``PhaseAgentTarget/allPhases``.
    public private(set) var allPhasesAgentChoice: PhaseAgentChoice
    /// Whether every Phase runs with ``allPhasesAgentChoice`` rather than its own. On unless the user
    /// turned it off. Changed through ``useAllPhasesAgentChoice(_:)``.
    public private(set) var usesAllPhasesAgentChoice: Bool
    /// What each Phase runs with while ``usesAllPhasesAgentChoice`` is off; kept, and ignored, while it is
    /// on. A Phase without an entry has no profile and is on "Agent default" for the rest. Changed through
    /// ``chooseAgentProfile(_:for:)``, ``chooseModel(_:for:)``, ``chooseEffort(_:for:)``,
    /// ``chooseFastMode(_:for:)`` and ``removeAgentProfile(_:)``, which keep the choices consistent.
    public private(set) var phaseAgentChoices: [PhaseKind: PhaseAgentChoice]
    /// Where the user says the GitHub CLI (`gh`) is, overriding auto-detection; `nil` when unset.
    public var gitHubCLIPath: String?
    /// The prefix of the branches new Workflows are created on, `<prefix>/<slug>`, as the user typed it;
    /// `nil` when unset. Read it through ``resolvedBranchPrefix``.
    public var branchPrefix: String?

    /// The branch prefix a new Workflow is created with: ``branchPrefix`` made git-safe, or `hercules`
    /// when it is unset or nothing usable is left.
    public var resolvedBranchPrefix: String {
        normalizedBranchPrefix(branchPrefix)
    }

    /// The Phases a choice can be made for. The PRD Phase runs no Session, so it has none.
    public static let choosablePhases: [PhaseKind] = [.design, .allocate, .execute, .validate]

    public init(
        agentProfiles: [AgentProfile] = AgentProfile.readyMade,
        allPhasesAgentChoice: PhaseAgentChoice = PhaseAgentChoice(),
        usesAllPhasesAgentChoice: Bool = true,
        phaseAgentChoices: [PhaseKind: PhaseAgentChoice] = [:],
        gitHubCLIPath: String? = nil,
        branchPrefix: String? = nil
    ) {
        self.agentProfiles = agentProfiles
        self.allPhasesAgentChoice = allPhasesAgentChoice
        self.usesAllPhasesAgentChoice = usesAllPhasesAgentChoice
        self.phaseAgentChoices = phaseAgentChoices
        self.gitHubCLIPath = gitHubCLIPath
        self.branchPrefix = branchPrefix
    }

    /// The profile a new Session of `phase` starts with: the one chosen for it, which must still exist
    /// and be connected.
    public func agentProfile(for phase: PhaseKind) throws -> AgentProfile {
        guard let id = choice(for: phase).profile, let profile = agentProfiles.first(where: { $0.id == id }) else {
            throw AgentError.agentNotConfigured(phase: phase)
        }
        return try Self.connected(profile)
    }

    /// The profile a Session reconnects with: the one it started with, which must still exist and be
    /// connected.
    func agentProfile(recorded id: AgentProfile.ID) throws -> AgentProfile {
        guard let profile = agentProfiles.first(where: { $0.id == id }) else {
            throw AgentError.agentProfileDeleted(id: id)
        }
        return try Self.connected(profile)
    }

    /// What `phase` runs with: the choice for all Phases while ``usesAllPhasesAgentChoice`` is on, and the
    /// Phase's own otherwise.
    public func choice(for phase: PhaseKind) -> PhaseAgentChoice {
        usesAllPhasesAgentChoice ? allPhasesAgentChoice : choice(for: .phase(phase))
    }

    /// The choice `target` holds, whether or not it is the one in use.
    public func choice(for target: PhaseAgentTarget) -> PhaseAgentChoice {
        switch target {
        case .allPhases: allPhasesAgentChoice
        case .phase(let phase): phaseAgentChoices[phase] ?? PhaseAgentChoice()
        }
    }

    /// The model chosen for `phase`: a value connecting its profile found, which a Session of the Phase asks
    /// the agent for with `session/set_config_option` each time its agent is started — when the Session is
    /// opened, and when it is reopened on a fresh process while the Phase is still on the profile it
    /// started with. `nil` means the agent's own default ("Agent default").
    public func model(for phase: PhaseKind) -> String? {
        choice(for: phase).model
    }

    /// The Effort chosen for `phase`: a value connecting its profile found on the Phase's model, which a
    /// Session of the Phase asks the agent for after the model, as it does the model. `nil` means the
    /// agent's own default ("Agent default").
    public func effort(for phase: PhaseKind) -> String? {
        choice(for: phase).effort
    }

    /// The Fast mode chosen for `phase`: a value connecting its profile found on the Phase's model, which a
    /// Session of the Phase asks the agent for after the Effort, as it does the model. `nil` means the
    /// agent's own default ("Agent default").
    public func fastMode(for phase: PhaseKind) -> String? {
        choice(for: phase).fastMode
    }

    /// What a Session of `phase` that started on `profileID` asks its agent for when the agent is started:
    /// the Phase's choice, provided the Phase is still on that profile, since its values belong to one
    /// agent. Otherwise nothing is chosen, and the agent's defaults stand.
    func choice(for phase: PhaseKind, startedWith profileID: AgentProfile.ID) -> PhaseAgentChoice {
        let choice = self.choice(for: phase)
        return choice.profile == profileID ? choice : PhaseAgentChoice()
    }

    /// Turns the choice for all Phases on or off. Turning it off gives each Phase without a choice of its
    /// own a copy of the choice for all Phases, so nothing changes until the user edits a Phase; a Phase
    /// that kept its choice from an earlier time it was off keeps it. Turning it on leaves the Phases'
    /// choices as they are, to come back the next time it is turned off.
    public mutating func useAllPhasesAgentChoice(_ isOn: Bool) {
        if !isOn, usesAllPhasesAgentChoice {
            let shared = allPhasesAgentChoice
            for phase in Self.choosablePhases where phaseAgentChoices[phase] == nil {
                updateChoice(for: .phase(phase)) { $0 = shared }
            }
        }
        usesAllPhasesAgentChoice = isOn
    }

    /// Chooses the profile `target` runs with, or clears the choice with `nil`. A different profile puts
    /// the target back on "Agent default" for the rest: a model, Effort or Fast mode value belongs to one
    /// agent.
    public mutating func chooseAgentProfile(_ id: AgentProfile.ID?, for target: PhaseAgentTarget) {
        updateChoice(for: target) { choice in
            if choice.profile != id { choice = PhaseAgentChoice() }
            choice.profile = id
        }
    }

    /// Chooses the model `target` runs on, or "Agent default" with `nil`. The target keeps each of its
    /// Effort and Fast mode while connecting the profile found it on the new model too, and goes back to "Agent
    /// default" for it otherwise.
    public mutating func chooseModel(_ value: String?, for target: PhaseAgentTarget) {
        let offered = modelOptions(for: target, on: value)
        updateChoice(for: target) { choice in
            choice.model = value
            choice.dropOptions(notIn: offered)
        }
    }

    /// Chooses the Effort `target` runs with, or "Agent default" with `nil`.
    public mutating func chooseEffort(_ value: String?, for target: PhaseAgentTarget) {
        updateChoice(for: target) { $0.effort = value }
    }

    /// Chooses the Fast mode `target` runs with, or "Agent default" with `nil`.
    public mutating func chooseFastMode(_ value: String?, for target: PhaseAgentTarget) {
        updateChoice(for: target) { $0.fastMode = value }
    }

    /// The Effort and Fast mode options connecting `target`'s profile found on `model`, or on the agent's
    /// default model with `nil`; `nil` when the target has no profile, or the profile has no such options.
    private func modelOptions(for target: PhaseAgentTarget, on model: String?) -> ModelOptions? {
        let profile = agentProfiles.first { $0.id == choice(for: target).profile }
        return profile?.modelOptions?.options(on: model)
    }

    /// Gives the profile to each choice in use that has none, on "Agent default" for the rest: the choice
    /// for all Phases, and each Phase's own while ``usesAllPhasesAgentChoice`` is off. A choice that has a
    /// profile, connected or not, keeps it.
    public mutating func assignAgentProfile(_ id: AgentProfile.ID) {
        let targets: [PhaseAgentTarget] = usesAllPhasesAgentChoice ? [] : Self.choosablePhases.map(PhaseAgentTarget.phase)
        for target in [.allPhases] + targets where choice(for: target).profile == nil {
            chooseAgentProfile(id, for: target)
        }
    }

    /// Puts each choice of the profile, for all Phases or one Phase, back on "Agent default" for each value
    /// its agent no longer offers, as its last connect found them: a model not on its list, and an Effort or
    /// Fast mode not offered on the choice's model, or on the agent's default model. Does nothing while the
    /// profile is disconnected.
    public mutating func pruneChoices(of id: AgentProfile.ID) {
        guard let profile = agentProfiles.first(where: { $0.id == id }),
              let models = profile.models,
              let modelOptions = profile.modelOptions
        else { return }
        for target in allTargets where choice(for: target).profile == id {
            updateChoice(for: target) { choice in
                if let model = choice.model, !models.offers(model) { choice.model = nil }
                choice.dropOptions(notIn: modelOptions.options(on: choice.model))
            }
        }
    }

    /// Removes the profile, and moves each choice of it, for all Phases or one Phase, to the first
    /// connected profile left, on "Agent default" for the rest. With no connected profile left, those
    /// choices have no profile.
    public mutating func removeAgentProfile(_ id: AgentProfile.ID) {
        agentProfiles.removeAll { $0.id == id }
        let replacement = agentProfiles.first(where: \.isConnected)?.id
        for target in allTargets where choice(for: target).profile == id {
            chooseAgentProfile(replacement, for: target)
        }
    }

    /// Takes the Agents tab's fields from `other` — ``agentProfiles``, ``allPhasesAgentChoice``,
    /// ``usesAllPhasesAgentChoice`` and ``phaseAgentChoices`` — and keeps the rest, which other Settings
    /// tabs own. A field the Agents tab comes to own is added here.
    public mutating func replaceAgentSettings(with other: AppConfig) {
        agentProfiles = other.agentProfiles
        allPhasesAgentChoice = other.allPhasesAgentChoice
        usesAllPhasesAgentChoice = other.usesAllPhasesAgentChoice
        phaseAgentChoices = other.phaseAgentChoices
    }

    /// Every choice there is: the one for all Phases, and each Phase's own that is set.
    private var allTargets: [PhaseAgentTarget] {
        [.allPhases] + phaseAgentChoices.keys.map(PhaseAgentTarget.phase)
    }

    /// Applies `change` to `target`'s choice, dropping a Phase's entry once nothing is chosen.
    private mutating func updateChoice(for target: PhaseAgentTarget, _ change: (inout PhaseAgentChoice) -> Void) {
        var choice = self.choice(for: target)
        change(&choice)
        switch target {
        case .allPhases:
            allPhasesAgentChoice = choice
        case .phase(let phase):
            phaseAgentChoices[phase] = choice == PhaseAgentChoice() ? nil : choice
        }
    }

    /// `profile`, provided it is connected: a disconnected profile runs no Phase.
    private static func connected(_ profile: AgentProfile) throws -> AgentProfile {
        guard profile.isConnected else { throw AgentError.agentProfileDisconnected(name: profile.name) }
        return profile
    }

    private enum CodingKeys: String, CodingKey {
        case agentProfiles
        case allPhasesAgentChoice
        case usesAllPhasesAgentChoice
        case phaseAgentChoices
        case gitHubCLIPath
        case branchPrefix
    }

    public init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        // A profile that doesn't decode is dropped rather than failing the whole config, which would
        // fall back to defaults and have the next save write them over every other profile.
        self.agentProfiles = try container.decodeIfPresent([LossyProfile].self, forKey: .agentProfiles)?
            .compactMap(\.profile)
            ?? AgentProfile.readyMade
        self.allPhasesAgentChoice = try container.decodeIfPresent(PhaseAgentChoice.self, forKey: .allPhasesAgentChoice)
            ?? PhaseAgentChoice()
        self.usesAllPhasesAgentChoice = try container.decodeIfPresent(Bool.self, forKey: .usesAllPhasesAgentChoice) ?? true
        // Keyed by the Phase's raw value on disk; a Phase this build doesn't know is dropped.
        self.phaseAgentChoices = Self.byPhase(
            try container.decodeIfPresent([String: PhaseAgentChoice].self, forKey: .phaseAgentChoices)
        )
        self.gitHubCLIPath = try container.decodeIfPresent(String.self, forKey: .gitHubCLIPath)
        self.branchPrefix = try container.decodeIfPresent(String.self, forKey: .branchPrefix)
    }

    /// `stored`, keyed by Phase rather than by the Phase's raw value, without the Phases this build
    /// doesn't know.
    private static func byPhase<Value>(_ stored: [String: Value]?) -> [PhaseKind: Value] {
        (stored ?? [:]).reduce(into: [:]) { result, entry in
            if let phase = PhaseKind(rawValue: entry.key) { result[phase] = entry.value }
        }
    }

    /// One stored profile, or `nil` when it doesn't decode.
    private struct LossyProfile: Decodable {
        let profile: AgentProfile?

        init(from decoder: any Decoder) throws {
            profile = try? AgentProfile(from: decoder)
        }
    }

    public func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(agentProfiles, forKey: .agentProfiles)
        if allPhasesAgentChoice != PhaseAgentChoice() {
            try container.encode(allPhasesAgentChoice, forKey: .allPhasesAgentChoice)
        }
        try container.encode(usesAllPhasesAgentChoice, forKey: .usesAllPhasesAgentChoice)
        try container.encode(Self.byRawValue(phaseAgentChoices), forKey: .phaseAgentChoices)
        try container.encodeIfPresent(gitHubCLIPath, forKey: .gitHubCLIPath)
        try container.encodeIfPresent(branchPrefix, forKey: .branchPrefix)
    }

    /// `values` keyed by each Phase's raw value, as stored on disk.
    private static func byRawValue<Value>(_ values: [PhaseKind: Value]) -> [String: Value] {
        values.reduce(into: [:]) { $0[$1.key.rawValue] = $1.value }
    }
}

/// Whose choice a Settings edit changes: the one for all Phases, or one Phase's own.
public enum PhaseAgentTarget: Hashable, Sendable {
    case allPhases
    case phase(PhaseKind)
}

/// What one Phase, or every Phase, runs with, chosen in Settings: its Agent profile, and the model, effort
/// and fast mode it asks that profile's agent for. Each `nil` leaves it unchosen: no profile, or the agent's
/// own default for the rest. Only a connected profile counts: see ``AppConfig/agentProfile(for:)``.
public struct PhaseAgentChoice: Codable, Equatable, Sendable {
    public var profile: AgentProfile.ID?
    public var model: String?
    public var effort: String?
    public var fastMode: String?

    public init(
        profile: AgentProfile.ID? = nil,
        model: String? = nil,
        effort: String? = nil,
        fastMode: String? = nil
    ) {
        self.profile = profile
        self.model = model
        self.effort = effort
        self.fastMode = fastMode
    }

    /// Puts the Effort and Fast mode back on "Agent default" unless `offered` has them: the options
    /// connecting the profile found on the choice's model, or `nil` when it found none.
    mutating func dropOptions(notIn offered: ModelOptions?) {
        if let effort, offered?.effort?.offers(effort) != true { self.effort = nil }
        if let fastMode, offered?.fastMode?.offers(fastMode) != true { self.fastMode = nil }
    }
}

extension AppConfig {
    /// `~/.hercules/config.json`, a sibling of the Workflows root directory.
    public static func defaultFile() -> URL {
        URL.homeDirectory.appending(path: ".hercules/config.json")
    }

    /// Reads the config at `url`. A missing, empty, or malformed file yields defaults; never throws.
    public static func load(from url: URL = defaultFile()) -> AppConfig {
        guard let data = try? Data(contentsOf: url), !data.isEmpty else { return AppConfig() }
        return (try? JSONDecoder().decode(AppConfig.self, from: data)) ?? AppConfig()
    }

    /// Writes pretty-printed, key-ordered JSON to `url`, creating the parent directory if needed.
    public func save(to url: URL = AppConfig.defaultFile()) throws {
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(),
            withIntermediateDirectories: true
        )
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
        try encoder.encode(self).write(to: url)
    }
}
