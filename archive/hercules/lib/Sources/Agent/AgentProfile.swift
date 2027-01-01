import Foundation

/// How to start an ACP agent: the command, its arguments, and environment variables set on top of the
/// inherited environment. What connecting a profile checks, and what a connected profile vouches for.
public struct AgentLaunch: Equatable, Sendable {
    /// An absolute path, a `~` path, or a bare name looked up on `PATH`.
    public var command: String
    public var arguments: [String]
    public var environment: [String: String]

    public init(command: String, arguments: [String] = [], environment: [String: String] = [:]) {
        self.command = command
        self.arguments = arguments
        self.environment = environment
    }
}

/// A named recipe for starting an ACP agent, stored in the app-level ``AppConfig``. A profile can only
/// be chosen for a Phase once it is connected, and changing how it starts disconnects it, dropping the
/// models and the per-model options connecting found.
///
/// Hercules never stores credentials: an agent that needs a login gets one through its own CLI, which
/// `loginHint` points to.
public struct AgentProfile: Codable, Equatable, Identifiable, Sendable {
    public let id: UUID
    public var name: String
    public var command: String {
        didSet { if command != oldValue { connection = .disconnected(nil) } }
    }
    public var arguments: [String] {
        didSet { if arguments != oldValue { connection = .disconnected(nil) } }
    }
    public var environment: [String: String] {
        didSet { if environment != oldValue { connection = .disconnected(nil) } }
    }
    /// Where to log in, e.g. "run `codex login`". `nil` shows ``genericLoginHint``.
    public var loginHint: String?
    /// Whether the profile is connected as it is currently launched, and what connecting found.
    public private(set) var connection: ProfileConnection

    public init(
        id: UUID = UUID(),
        name: String,
        command: String,
        arguments: [String] = [],
        environment: [String: String] = [:],
        loginHint: String? = nil,
        connection: ProfileConnection = .disconnected(nil)
    ) {
        self.id = id
        self.name = name
        self.command = command
        self.arguments = arguments
        self.environment = environment
        self.loginHint = loginHint
        self.connection = connection
    }

    public var launch: AgentLaunch {
        AgentLaunch(command: command, arguments: arguments, environment: environment)
    }

    /// Whether the profile is connected, so a Phase can run it.
    public var isConnected: Bool {
        if case .connected = connection { true } else { false }
    }

    /// The models the agent offered when the profile connected, or `nil` while it is disconnected. An
    /// agent that offers no `model` option connects with an empty list.
    public var models: ConfigChoices? {
        if case .connected(let models, _) = connection { models } else { nil }
    }

    /// The Effort and Fast mode options the agent offered on its default model and on each of ``models``
    /// when the profile connected, or `nil` while it is disconnected.
    public var modelOptions: PerModelOptions? {
        if case .connected(_, let modelOptions) = connection { modelOptions } else { nil }
    }

    /// Records a connect's outcome, provided the profile still starts the way `launch` did: a connect that
    /// finishes after its profile was edited vouches for nothing. A pass connects the profile with the
    /// models and per-model options it found; a failure disconnects it, as not logged in when the agent
    /// said so.
    public mutating func recordConnect(of launch: AgentLaunch, result: AgentProfileConnectResult) {
        guard launch == self.launch else { return }
        switch result {
        case .passed(let models, let modelOptions):
            connection = .connected(models: models, modelOptions: modelOptions)
        case .notLoggedIn:
            connection = .disconnected(.notLoggedIn)
        default:
            connection = .disconnected(.connectFailed)
        }
    }

    /// Disconnects the profile, saying why when `reason` is known.
    public mutating func disconnect(_ reason: DisconnectReason?) {
        connection = .disconnected(reason)
    }

    private enum CodingKeys: String, CodingKey {
        case id, name, command, arguments, environment, loginHint, isConnected, disconnectReason, models, modelOptions
        /// What `isConnected` was called before profiles connected.
        case isTested
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        let isConnected = try container.decodeIfPresent(Bool.self, forKey: .isConnected)
            ?? container.decodeIfPresent(Bool.self, forKey: .isTested)
            ?? false
        let connection: ProfileConnection
        // A profile connected before Hercules looked for models or their options has none, so it counts as
        // disconnected until it connects again.
        if isConnected,
           let models = try? container.decodeIfPresent(ConfigChoices.self, forKey: .models),
           let modelOptions = try? container.decodeIfPresent(PerModelOptions.self, forKey: .modelOptions)
        {
            connection = .connected(models: models, modelOptions: modelOptions)
        } else if isConnected {
            connection = .disconnected(nil)
        } else {
            connection = .disconnected(try? container.decodeIfPresent(DisconnectReason.self, forKey: .disconnectReason))
        }
        self.init(
            id: try container.decode(UUID.self, forKey: .id),
            name: try container.decode(String.self, forKey: .name),
            command: try container.decode(String.self, forKey: .command),
            arguments: try container.decodeIfPresent([String].self, forKey: .arguments) ?? [],
            environment: try container.decodeIfPresent([String: String].self, forKey: .environment) ?? [:],
            loginHint: try container.decodeIfPresent(String.self, forKey: .loginHint),
            connection: connection
        )
    }

    public func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(id, forKey: .id)
        try container.encode(name, forKey: .name)
        try container.encode(command, forKey: .command)
        try container.encode(arguments, forKey: .arguments)
        try container.encode(environment, forKey: .environment)
        try container.encodeIfPresent(loginHint, forKey: .loginHint)
        switch connection {
        case .connected(let models, let modelOptions):
            try container.encode(true, forKey: .isConnected)
            try container.encode(models, forKey: .models)
            try container.encode(modelOptions, forKey: .modelOptions)
        case .disconnected(let reason):
            try container.encode(false, forKey: .isConnected)
            try container.encodeIfPresent(reason, forKey: .disconnectReason)
        }
    }
}

/// Whether an Agent profile can run a Phase. Connecting starts the agent, checks it, finds the models
/// and per-model options it offers and sends it a tiny prompt; only a connected profile runs a Phase.
public enum ProfileConnection: Equatable, Sendable {
    /// The profile connected as it is currently launched, and the agent offered `models`, with
    /// `modelOptions` on its default model and on each of them.
    case connected(models: ConfigChoices, modelOptions: PerModelOptions)
    /// The profile can't run a Phase until it connects; `nil` when there's no reason to give: it never
    /// connected, or how it starts has changed since it did.
    case disconnected(DisconnectReason?)
}

/// Why an Agent profile is disconnected.
public enum DisconnectReason: String, Codable, CaseIterable, Equatable, Sendable {
    /// The agent says it isn't logged in.
    case notLoggedIn
    /// The agent refused the model saved for a Phase.
    case refusedModel
    /// The agent refused the Effort saved for a Phase.
    case refusedEffort
    /// The agent refused the Fast mode saved for a Phase.
    case refusedFastMode
    /// The last connect failed.
    case connectFailed

    public var title: String {
        switch self {
        case .notLoggedIn: "not logged in"
        case .refusedModel: "the agent refused the saved model"
        case .refusedEffort: "the agent refused the saved Effort"
        case .refusedFastMode: "the agent refused the saved Fast mode"
        case .connectFailed: "the last connect failed"
        }
    }
}

extension AgentProfile {
    /// Shown for a profile without a ``loginHint`` of its own.
    public static let genericLoginHint =
        "If this agent needs a login, sign in with its own command-line tool. Hercules never asks for or stores credentials."

    /// Claude through its ACP adapter, `@agentclientprotocol/claude-agent-acp`.
    public static let claudeAgentACP = AgentProfile(
        id: UUID(uuidString: "A6E0C1A0-5C1D-4E0A-9C6B-000000000001")!,
        name: "Claude",
        command: "claude-agent-acp",
        loginHint: "Log in with Claude Code: run `claude`, then `/login`."
    )

    /// Codex through its app-server-based ACP adapter, `agentclientprotocol/codex-acp`.
    public static let codexACP = AgentProfile(
        id: UUID(uuidString: "A6E0C1A0-5C1D-4E0A-9C6B-000000000002")!,
        name: "Codex",
        command: "codex-acp",
        loginHint: "Log in with the Codex CLI: run `codex login`."
    )

    /// OpenCode, which speaks ACP itself through `opencode acp`.
    public static let openCode = AgentProfile(
        id: UUID(uuidString: "A6E0C1A0-5C1D-4E0A-9C6B-000000000003")!,
        name: "OpenCode",
        command: "opencode",
        arguments: ["acp"],
        loginHint: "Log in with OpenCode: run `opencode auth login`."
    )

    /// Grok, which speaks ACP itself through `grok agent stdio`. `grok agent stdio` rejects
    /// `--no-auto-update`, so the update check is switched off through the environment instead.
    public static let grok = AgentProfile(
        id: UUID(uuidString: "A6E0C1A0-5C1D-4E0A-9C6B-000000000004")!,
        name: "Grok",
        command: "grok",
        arguments: ["agent", "stdio"],
        environment: ["GROK_DISABLE_AUTOUPDATER": "1"],
        loginHint: "Log in with Grok: run `grok login`."
    )

    /// The profiles Hercules ships with, all disconnected. Hercules doesn't install the adapters.
    public static let readyMade = [claudeAgentACP, codexACP, openCode, grok]
}
