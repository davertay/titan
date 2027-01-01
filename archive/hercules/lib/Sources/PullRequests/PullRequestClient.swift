import Agent
import Dependencies
import DependenciesMacros
import Foundation

/// Where the forge's command-line tool was found, or why it wasn't.
public enum ToolLocation: Equatable, Sendable {
    case found(URL)
    /// No custom path is set, and the tool is in none of the places auto-detection looks.
    case notFound
    /// The custom path from Settings names nothing.
    case customPathNotFound(String)
    /// Something is there, but it isn't an executable file.
    case notExecutable(URL)
}

/// A command the forge's tool ran that failed.
public struct CommandFailure: Error, Equatable, Sendable, LocalizedError {
    /// The tool that ran.
    public var tool: URL
    /// The command as a user would type it, e.g. `gh api user`.
    public var command: String
    /// The tool's own error text.
    public var message: String

    public init(tool: URL, command: String, message: String) {
        self.tool = tool
        self.command = command
        self.message = message
    }

    public var errorDescription: String? {
        "`\(command)` failed: \(message)"
    }
}

/// The account the forge's tool acts as.
public struct Connection: Equatable, Sendable {
    public var tool: URL
    public var version: String
    public var account: String
    public var host: String

    public init(tool: URL, version: String, account: String, host: String) {
        self.tool = tool
        self.version = version
        self.account = account
        self.host = host
    }
}

/// What checking the connection to the forge found.
public enum ConnectionCheck: Equatable, Sendable {
    case connected(Connection)
    /// The tool couldn't be found or run.
    case unavailable(ToolLocation)
    /// The tool ran, and one of its commands failed.
    case failed(CommandFailure)
}

/// Whether the forge's tool can open pull requests for a repository.
public enum RepositoryCheck: Equatable, Sendable {
    /// The tool is logged in, and its account can write to the repository.
    case usable
    /// The tool couldn't be found or run, or isn't logged in.
    case noConnection(ConnectionCheck)
    /// Looking the repository up failed: it isn't on the forge, or the account can't see it.
    case failed(CommandFailure)
    /// The account can see the repository but not write to it; `permission` is the access it has.
    case readOnly(permission: String)

    /// Decides from the account's access to the repository, as GitHub names it: `ADMIN`, `MAINTAIN` and
    /// `WRITE` can push and open pull requests; `TRIAGE`, `READ` and no access can't.
    init(permission: String) {
        self = ["ADMIN", "MAINTAIN", "WRITE"].contains(permission) ? .usable : .readOnly(permission: permission)
    }

    public var isUsable: Bool { self == .usable }

    /// Why pull requests can't be opened from the app for the repository, in a sentence; `nil` when they
    /// can.
    public var problem: String? {
        switch self {
        case .usable: nil
        case .noConnection(.unavailable): "The GitHub CLI (gh) couldn't be found."
        case .noConnection: "The GitHub CLI (gh) isn't logged in to GitHub."
        case .failed: "GitHub couldn't look up this repository."
        case .readOnly: "Your GitHub account can't push to this repository."
        }
    }
}

/// A pull request on the forge.
public struct PullRequest: Equatable, Sendable {
    public var number: Int
    public var url: URL

    public init(number: Int, url: URL) {
        self.number = number
        self.url = url
    }

    /// Reads the pull request's URL, e.g. `https://github.com/acme/widgets/pull/42`, from the last line
    /// `gh pr create` prints.
    init?(createOutput: String) {
        guard let line = createOutput.split(whereSeparator: \.isNewline).last,
              let url = URL(string: line.trimmingCharacters(in: .whitespaces)),
              url.pathComponents.dropLast().last == "pull",
              let number = Int(url.lastPathComponent)
        else { return nil }
        self.init(number: number, url: url)
    }
}

/// Where a pull request stands, combining its own state with its CI checks. Review decisions play no
/// part.
public enum PullRequestStatus: Equatable, Sendable {
    /// Open, with checks still running and none failing.
    case checksRunning
    /// Open, with every check passing, or none configured.
    case passing
    /// Open, with at least one check failing.
    case failing
    case merged
    /// Closed without merging.
    case closed

    /// Whether the pull request is done with, so its status won't change again.
    public var isFinal: Bool {
        self == .merged || self == .closed
    }

    /// Decides from GitHub's names for the pull request's state (`OPEN`, `MERGED`, `CLOSED`) and for
    /// each check's state, as ``checkState(status:conclusion:state:)`` gives it. A failing check
    /// outweighs a running one. `nil` for a pull request state GitHub doesn't have.
    init?(state: String, checks: [String]) {
        switch state {
        case "MERGED": self = .merged
        case "CLOSED": self = .closed
        case "OPEN":
            if checks.contains(where: { Self.failingStates.contains($0) }) {
                self = .failing
            } else if checks.allSatisfy({ Self.passingStates.contains($0) }) {
                self = .passing
            } else {
                self = .checksRunning
            }
        default: return nil
        }
    }

    /// What `gh pr view --json state,statusCheckRollup` prints, read into a status.
    init?(viewOutput: String) {
        guard let viewed = try? JSONDecoder().decode(ViewedStatus.self, from: Data(viewOutput.utf8)) else {
            return nil
        }
        self.init(
            state: viewed.state,
            checks: (viewed.statusCheckRollup ?? []).map {
                Self.checkState(status: $0.status, conclusion: $0.conclusion, state: $0.state)
            }
        )
    }

    /// One check's state, the way `gh pr checks` reads it. The rollup mixes Actions check runs, which
    /// carry a `status` and, once `COMPLETED`, a `conclusion`, with commit statuses, which carry a
    /// `state`.
    static func checkState(status: String?, conclusion: String?, state: String?) -> String {
        if let state, !state.isEmpty { return state }
        return status == "COMPLETED" ? conclusion ?? "" : status ?? ""
    }

    /// Check states that count as passing: skipped and neutral checks don't hold a pull request back.
    static let passingStates: Set<String> = ["SUCCESS", "SKIPPED", "NEUTRAL"]

    static let failingStates: Set<String> = [
        "ERROR", "FAILURE", "CANCELLED", "TIMED_OUT", "ACTION_REQUIRED", "STARTUP_FAILURE",
    ]

    /// The parts of `gh pr view --json state,statusCheckRollup` the status reads.
    private struct ViewedStatus: Decodable {
        var state: String
        var statusCheckRollup: [Check]?

        struct Check: Decodable {
            var status: String?
            var conclusion: String?
            var state: String?
        }
    }
}

/// Opening a pull request failed.
public enum PullRequestError: Error, Equatable, Sendable, LocalizedError {
    /// The tool couldn't be found.
    case unavailable(ToolLocation)
    /// The tool ran, and its command failed.
    case failed(CommandFailure)

    public var errorDescription: String? {
        switch self {
        case .unavailable: "The GitHub CLI (gh) couldn't be found. Check its path in Settings."
        case .failed(let failure): failure.errorDescription
        }
    }
}

/// Pull-request and repository operations against the Workflow's forge. The live value runs the GitHub
/// CLI, resolving it on every call from the custom path in ``AppConfig`` or auto-detection, so callers
/// never name the tool.
@DependencyClient
public struct PullRequestClient: Sendable {
    /// Where auto-detection finds the tool, ignoring any custom path.
    public var detectTool: @Sendable () async -> ToolLocation = { .notFound }
    /// Finds the tool, then asks it for its version and the account and host it acts as.
    public var checkConnection: @Sendable () async -> ConnectionCheck = { .unavailable(.notFound) }
    /// Whether the tool can open pull requests for the repository checked out at `worktree`: it is found,
    /// logged in, and its account can write to the repository.
    public var checkRepository: @Sendable (_ worktree: URL) async -> RepositoryCheck = { _ in
        .noConnection(.unavailable(.notFound))
    }
    /// Opens a pull request, not a draft, from the pushed branch checked out at `worktree` against the
    /// repository's default branch.
    public var createPullRequest: @Sendable (_ worktree: URL, _ title: String, _ body: String) async throws -> PullRequest
    /// The pull request for the branch checked out at `worktree`, however it was opened — in the
    /// browser, say — or `nil` when the branch has none.
    public var findPullRequest: @Sendable (_ worktree: URL) async throws -> PullRequest?
    /// Where the pull request at `url` stands now: its state and its CI checks. Never cached.
    public var status: @Sendable (_ pullRequest: URL) async throws -> PullRequestStatus
}

extension PullRequestClient {
    /// The directories auto-detection looks in for the tool, in order, before the login shell's `PATH`.
    public static var wellKnownToolDirectories: [String] { GitHubCLI.wellKnownDirectories }
}

extension PullRequestClient: DependencyKey {
    public static var liveValue: PullRequestClient { .gitHub(runner: .live()) }

    /// Runs the GitHub CLI through `runner`, with the custom path read from ``AppConfig`` and the
    /// identity from ``GitHubTokenClient`` on each call.
    static func gitHub(
        runner: ProcessRunner,
        inspect: @escaping @Sendable (URL) -> AgentCommand.Resolution = { AgentCommand.inspect($0) }
    ) -> PullRequestClient {
        @Sendable func cli() -> GitHubCLI { .current(runner: runner, inspect: inspect) }
        return PullRequestClient(
            detectTool: { await cli().detect() },
            checkConnection: { await cli().check() },
            checkRepository: { await cli().checkRepository(at: $0) },
            createPullRequest: { try await cli().createPullRequest(in: $0, title: $1, body: $2) },
            findPullRequest: { try await cli().findPullRequest(in: $0) },
            status: { try await cli().status(of: $0) }
        )
    }

    /// Finds no tool, so a test that needs one must stub it.
    public static let testValue = PullRequestClient(
        detectTool: { .notFound },
        checkConnection: { .unavailable(.notFound) },
        checkRepository: { _ in .noConnection(.unavailable(.notFound)) },
        createPullRequest: { _, _, _ in throw PullRequestError.unavailable(.notFound) },
        findPullRequest: { _ in throw PullRequestError.unavailable(.notFound) },
        status: { _ in throw PullRequestError.unavailable(.notFound) }
    )

    public static let previewValue = PullRequestClient(
        detectTool: { .found(URL(fileURLWithPath: "/opt/homebrew/bin/gh")) },
        checkConnection: {
            .connected(Connection(
                tool: URL(fileURLWithPath: "/opt/homebrew/bin/gh"),
                version: "2.62.0 (2024-11-14)",
                account: "octocat",
                host: "github.com"
            ))
        },
        checkRepository: { _ in .usable },
        createPullRequest: { _, _, _ in
            PullRequest(number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!)
        },
        findPullRequest: { _ in nil },
        status: { _ in .passing }
    )
}

extension DependencyValues {
    public var pullRequestClient: PullRequestClient {
        get { self[PullRequestClient.self] }
        set { self[PullRequestClient.self] = newValue }
    }
}

extension GitHubCLI {
    /// The GitHub CLI as Settings has it now: the custom path read from ``AppConfig`` and the identity
    /// from ``GitHubTokenClient``.
    static func current(
        runner: ProcessRunner,
        inspect: @escaping @Sendable (URL) -> AgentCommand.Resolution
    ) -> GitHubCLI {
        @Dependency(\.appConfigClient) var appConfigClient
        @Dependency(\.gitHubTokenClient) var gitHubTokenClient
        return GitHubCLI(
            customPath: appConfigClient.load().gitHubCLIPath,
            identity: gitHubTokenClient.environment(),
            runner: runner,
            inspect: inspect
        )
    }
}

extension AgentEnvironmentClient {
    /// Gives every agent Hercules's GitHub identity — `GH_TOKEN` when a token is saved, nothing otherwise,
    /// so their `gh` uses its own login — and the directory of the `gh` Hercules finds on their `PATH`.
    /// Both are read afresh for each agent process.
    public static var gitHub: AgentEnvironmentClient { .gitHub(runner: .live()) }

    static func gitHub(
        runner: ProcessRunner,
        inspect: @escaping @Sendable (URL) -> AgentCommand.Resolution = { AgentCommand.inspect($0) }
    ) -> AgentEnvironmentClient {
        AgentEnvironmentClient(environment: {
            await GitHubCLI.current(runner: runner, inspect: inspect).agentEnvironment()
        })
    }
}
