import Dependencies
import DependenciesMacros

/// What Hercules adds to every agent process it starts, on top of the app's environment and beneath the
/// Agent profile's own. Agents get Hercules's GitHub identity this way, so the `gh` they run acts as the
/// account Hercules opens pull requests as.
public struct AgentEnvironment: Equatable, Sendable {
    /// Variables set unless the profile sets them itself, e.g. `GH_TOKEN`.
    public var variables: [String: String]
    /// Directories put on `PATH` unless the profile sets `PATH` itself, e.g. the one `gh` was found in.
    public var pathDirectories: [String]

    public init(variables: [String: String] = [:], pathDirectories: [String] = []) {
        self.variables = variables
        self.pathDirectories = pathDirectories
    }
}

/// Supplies the ``AgentEnvironment``. Asked afresh for each agent process and before each Turn on a
/// running one, so a changed GitHub token or `gh` path reaches the next Turn without relaunching the
/// app. What it supplies lives only in memory and in the agents' process environments: never in the
/// Agent profile, the Store, a prompt or a log.
@DependencyClient
public struct AgentEnvironmentClient: Sendable {
    public var environment: @Sendable () async -> AgentEnvironment = { AgentEnvironment() }
}

extension AgentEnvironmentClient: DependencyKey {
    /// Adds nothing. The app replaces it at launch with one carrying its GitHub identity, which lives in
    /// a module built on this one.
    public static let liveValue = AgentEnvironmentClient(environment: { AgentEnvironment() })

    public static let testValue = liveValue
}

extension DependencyValues {
    public var agentEnvironmentClient: AgentEnvironmentClient {
        get { self[AgentEnvironmentClient.self] }
        set { self[AgentEnvironmentClient.self] = newValue }
    }
}
