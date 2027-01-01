import Agent
import Foundation

/// The GitHub CLI (`gh`), found and run the way ``PullRequestClient`` needs. Every call resolves `gh`
/// afresh, so a newly installed `gh` or a changed custom path takes effect without a relaunch.
struct GitHubCLI: Sendable {
    /// The user's custom path from Settings; `nil` or blank defers to auto-detection.
    var customPath: String?
    /// The GitHub identity `gh` runs with, from ``GitHubTokenClient/environment()``.
    var identity: [String: String] = [:]
    var runner: ProcessRunner
    /// What is at a path. The live value looks at the real file system.
    var inspect: @Sendable (URL) -> AgentCommand.Resolution = { AgentCommand.inspect($0) }
    /// The app's own `PATH`, which an app launched from Finder or the Dock inherits from launchd.
    var inheritedPath: String? = ProcessInfo.processInfo.environment["PATH"]
    /// The user's login shell, asked for its `PATH` as the last resort.
    var loginShell: URL = Self.userLoginShell()

    /// Where Homebrew installs `gh` on Apple silicon, then on Intel. Tried before the login shell, which
    /// is slower to ask.
    static let wellKnownDirectories = ["/opt/homebrew/bin", "/usr/local/bin"]

    /// Finds `gh`: the custom path when one is set, and nothing else; otherwise the well-known
    /// directories, then the login shell's `PATH`.
    func locate() async -> ToolLocation {
        guard let customPath = customPath?.trimmingCharacters(in: .whitespacesAndNewlines), !customPath.isEmpty else {
            return await detect()
        }
        switch AgentCommand.resolve(customPath, searchPath: environmentPath, inspect: inspect) {
        case .found(let url): return .found(url)
        case .notExecutable(let url): return .notExecutable(url)
        case .notFound: return .customPathNotFound(customPath)
        }
    }

    /// Finds `gh` ignoring any custom path: the well-known directories, then the login shell's `PATH`.
    func detect() async -> ToolLocation {
        let wellKnown = AgentCommand.resolve(
            "gh", searchPath: Self.wellKnownDirectories.joined(separator: ":"), inspect: inspect
        )
        if case .found(let url) = wellKnown { return .found(url) }
        let onLoginPath: AgentCommand.Resolution = if let path = await loginShellPath() {
            AgentCommand.resolve("gh", searchPath: path, inspect: inspect)
        } else {
            .notFound
        }
        switch (onLoginPath, wellKnown) {
        case (.found(let url), _): return .found(url)
        case (.notExecutable(let url), _), (_, .notExecutable(let url)): return .notExecutable(url)
        default: return .notFound
        }
    }

    /// The `PATH` `gh` runs with: the app's, widened with Homebrew's directories so `gh` finds `git`
    /// and the credential helpers it calls.
    var environmentPath: String {
        AgentCommand.augmentedPath(inherited: inheritedPath)
    }

    /// The `PATH` an interactive Terminal would start with, or `nil` when the shell can't say.
    private func loginShellPath() async -> String? {
        guard let output = try? await runner.run(loginShell, ["-l", "-c", "/usr/bin/printenv PATH"], [:], nil),
              output.status == 0
        else { return nil }
        // The last line, since a chatty profile may print before the command runs.
        return output.standardOutput
            .split(whereSeparator: \.isNewline)
            .last
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .flatMap { $0.isEmpty ? nil : $0 }
    }

    /// What every agent process is given so the `gh` it runs is this one, acting as the same account:
    /// the GitHub identity, and the directory `gh` is found in for its `PATH` — none when it isn't found.
    func agentEnvironment() async -> AgentEnvironment {
        guard case .found(let gh) = await locate() else { return AgentEnvironment(variables: identity) }
        return AgentEnvironment(variables: identity, pathDirectories: [gh.deletingLastPathComponent().path])
    }

    /// Runs the `gh` at `gh` with `arguments`, in `directory` when given, failing with `gh`'s own error
    /// text. `command` is how the failure names what ran, when the arguments are too long to spell out.
    private func run(
        _ gh: URL, _ arguments: [String], in directory: URL? = nil, command: String? = nil
    ) async -> Result<ProcessOutput, CommandFailure> {
        let command = command ?? Self.commandLine(arguments)
        do {
            let output = try await runner.run(
                gh, arguments, identity.merging(["PATH": environmentPath]) { $1 }, directory
            )
            guard output.status == 0 else {
                let message = [output.standardError, output.standardOutput]
                    .map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }
                    .first { !$0.isEmpty }
                    ?? "It exited with status \(output.status)."
                return .failure(CommandFailure(tool: gh, command: command, message: message))
            }
            return .success(output)
        } catch {
            return .failure(CommandFailure(tool: gh, command: command, message: error.localizedDescription))
        }
    }

    /// Runs `gh` as ``run(_:_:in:command:)`` does, then reads its answer with `read`. When `read` can't,
    /// fails naming the same command, saying the answer wasn't `expected`.
    private func run<Answer>(
        _ gh: URL,
        _ arguments: [String],
        in directory: URL? = nil,
        command: String? = nil,
        expecting expected: String,
        read: (String) -> Answer?
    ) async -> Result<Answer, CommandFailure> {
        let command = command ?? Self.commandLine(arguments)
        return await run(gh, arguments, in: directory, command: command).flatMap { output in
            guard let answer = read(output.standardOutput) else {
                return .failure(CommandFailure(
                    tool: gh, command: command, message: "Its answer wasn't \(expected): \(output.standardOutput)"
                ))
            }
            return .success(answer)
        }
    }

    /// `gh` run with `arguments`, as a user would type it.
    private static func commandLine(_ arguments: [String]) -> String {
        (["gh"] + arguments).joined(separator: " ")
    }

    /// Reads `gh`'s JSON answer as `Answer`, or `nil` when it isn't one.
    private static func json<Answer: Decodable>(_: Answer.Type) -> (String) -> Answer? {
        { try? JSONDecoder().decode(Answer.self, from: Data($0.utf8)) }
    }

    /// Finds `gh`, throwing where it looked when it isn't there.
    private func locatedGH() async throws(PullRequestError) -> URL {
        let location = await locate()
        guard case .found(let gh) = location else { throw .unavailable(location) }
        return gh
    }

    /// Finds `gh`, then asks it for its version and the account it acts as.
    func check() async -> ConnectionCheck {
        let location = await locate()
        guard case .found(let gh) = location else { return .unavailable(location) }

        let version: String
        switch await run(gh, ["--version"]) {
        case .success(let output): version = Self.version(from: output.standardOutput)
        case .failure(let failure): return .failed(failure)
        }

        switch await run(gh, ["api", "user"], expecting: "a GitHub user", read: Self.json(User.self)) {
        case .success(let user):
            return .connected(Connection(
                tool: gh,
                version: version,
                account: user.login,
                host: user.htmlURL.flatMap { URL(string: $0)?.host() } ?? "github.com"
            ))
        case .failure(let failure):
            return .failed(failure)
        }
    }

    /// Checks that `gh` can open pull requests for the repository checked out at `worktree`: it is found,
    /// it is logged in, and that account can write to the repository.
    func checkRepository(at worktree: URL) async -> RepositoryCheck {
        let connection = await check()
        guard case .connected(let gh) = connection else { return .noConnection(connection) }

        switch await run(
            gh.tool, ["repo", "view", "--json", "viewerPermission"], in: worktree,
            expecting: "a repository", read: Self.json(Repository.self)
        ) {
        case .success(let repository): return RepositoryCheck(permission: repository.viewerPermission)
        case .failure(let failure): return .failed(failure)
        }
    }

    /// Opens a pull request, not a draft, from the branch checked out at `worktree` against the
    /// repository's default branch. The branch must already be pushed.
    func createPullRequest(in worktree: URL, title: String, body: String) async throws(PullRequestError) -> PullRequest {
        let gh = try await locatedGH()
        return try await run(
            gh, ["pr", "create", "--title", title, "--body", body], in: worktree, command: "gh pr create",
            expecting: "a pull request URL", read: PullRequest.init(createOutput:)
        )
        .mapError(PullRequestError.failed)
        .get()
    }

    /// The pull request for the branch checked out at `worktree`, however it was opened, or `nil` when
    /// the branch has none.
    func findPullRequest(in worktree: URL) async throws(PullRequestError) -> PullRequest? {
        let gh = try await locatedGH()
        switch await run(
            gh, ["pr", "view", "--json", "number,url"], in: worktree,
            expecting: "a pull request", read: Self.json(ViewedPullRequest.self)
        ) {
        case .success(let viewed):
            return PullRequest(number: viewed.number, url: viewed.url)
        case .failure(let failure) where failure.message.hasPrefix("no pull requests found"):
            return nil
        case .failure(let failure):
            throw .failed(failure)
        }
    }

    /// Where the pull request at `url` stands: its state and its CI checks, in one call. Named by URL,
    /// so it needs no repository checked out.
    func status(of url: URL) async throws(PullRequestError) -> PullRequestStatus {
        let gh = try await locatedGH()
        return try await run(
            gh, ["pr", "view", url.absoluteString, "--json", "state,statusCheckRollup"],
            command: "gh pr view --json state,statusCheckRollup",
            expecting: "a pull request's status", read: PullRequestStatus.init(viewOutput:)
        )
        .mapError(PullRequestError.failed)
        .get()
    }

    /// `gh version 2.62.0 (2024-11-14)` → `2.62.0 (2024-11-14)`.
    static func version(from output: String) -> String {
        let firstLine = output.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let version = firstLine.hasPrefix("gh version ") ? String(firstLine.dropFirst("gh version ".count)) : firstLine
        return version.trimmingCharacters(in: .whitespaces)
    }

    /// The parts of `gh api user` the check reports. `html_url` carries the host, so a GitHub
    /// Enterprise Server login shows its own.
    private struct User: Decodable {
        var login: String
        var htmlURL: String?

        enum CodingKeys: String, CodingKey {
            case login
            case htmlURL = "html_url"
        }
    }

    /// The part of `gh repo view --json viewerPermission` the repository check reads.
    private struct Repository: Decodable {
        var viewerPermission: String
    }

    /// The parts of `gh pr view --json number,url` adopting a pull request reads.
    private struct ViewedPullRequest: Decodable {
        var number: Int
        var url: URL
    }

    /// The user's login shell from the user database, falling back to `$SHELL`, then zsh.
    static func userLoginShell() -> URL {
        if let entry = getpwuid(getuid()), let shell = entry.pointee.pw_shell {
            let path = String(cString: shell)
            if !path.isEmpty { return URL(fileURLWithPath: path) }
        }
        return URL(fileURLWithPath: ProcessInfo.processInfo.environment["SHELL"] ?? "/bin/zsh")
    }
}
