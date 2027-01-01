import Agent
import Dependencies
import Foundation
import Testing

@testable import PullRequests

@Suite("GitHubCLI — finding and checking gh")
struct GitHubCLITests {
    private static let loginShell = URL(fileURLWithPath: "/bin/zsh")
    private static let homebrew = URL(fileURLWithPath: "/opt/homebrew/bin/gh")
    private static let intelHomebrew = URL(fileURLWithPath: "/usr/local/bin/gh")

    /// A recorded call to the stubbed process runner.
    private struct Call: Equatable {
        var executable: URL
        var arguments: [String]
        var environment: [String: String]
        var directory: URL? = nil
    }

    /// A `gh` over a stub file system holding `executables` (and `nonExecutables`) and a stub runner
    /// answering through `answer`. Records every process it runs in `calls`.
    private func cli(
        customPath: String? = nil,
        executables: Set<String> = [],
        nonExecutables: Set<String> = [],
        calls: LockIsolated<[Call]> = LockIsolated([]),
        answer: @escaping @Sendable (URL, [String]) throws -> ProcessOutput = { _, _ in ProcessOutput(status: 1) }
    ) -> GitHubCLI {
        GitHubCLI(
            customPath: customPath,
            runner: ProcessRunner { executable, arguments, environment, directory in
                calls.withValue { $0.append(Call(executable: executable, arguments: arguments, environment: environment, directory: directory)) }
                return try answer(executable, arguments)
            },
            inspect: { url in
                if executables.contains(url.path) { return .found(url) }
                if nonExecutables.contains(url.path) { return .notExecutable(url) }
                return .notFound
            },
            inheritedPath: "/usr/bin:/bin:/usr/sbin:/sbin",
            loginShell: Self.loginShell
        )
    }

    /// A login shell whose `PATH` is `path`.
    private func loginPath(_ path: String) -> @Sendable (URL, [String]) throws -> ProcessOutput {
        { executable, arguments in
            guard executable == Self.loginShell else { return ProcessOutput(status: 1) }
            return ProcessOutput(standardOutput: "Welcome back!\n\(path)\n")
        }
    }

    // MARK: - Resolution order

    @Test func aCustomPathWinsOverEverythingElse() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(
            customPath: " /Users/me/bin/gh ",
            executables: ["/Users/me/bin/gh", Self.homebrew.path],
            calls: calls
        )

        #expect(await cli.locate() == .found(URL(fileURLWithPath: "/Users/me/bin/gh")))
        #expect(calls.value.isEmpty)
    }

    @Test func aCustomPathThatNamesNothingFailsWithoutFallingBack() async {
        let cli = cli(customPath: "/Users/me/bin/gh", executables: [Self.homebrew.path])

        #expect(await cli.locate() == .customPathNotFound("/Users/me/bin/gh"))
    }

    @Test func aCustomPathThatIsntExecutableSaysSo() async {
        let cli = cli(customPath: "/Users/me/bin/gh", nonExecutables: ["/Users/me/bin/gh"])

        #expect(await cli.locate() == .notExecutable(URL(fileURLWithPath: "/Users/me/bin/gh")))
    }

    @Test func aBlankCustomPathMeansAutoDetect() async {
        let cli = cli(customPath: "  ", executables: [Self.homebrew.path])

        #expect(await cli.locate() == .found(Self.homebrew))
    }

    @Test func appleSiliconHomebrewComesBeforeIntelHomebrew() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.homebrew.path, Self.intelHomebrew.path], calls: calls)

        #expect(await cli.locate() == .found(Self.homebrew))
        #expect(calls.value.isEmpty)
    }

    @Test func intelHomebrewIsFoundWithoutAskingTheLoginShell() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.intelHomebrew.path, "/Users/me/.local/bin/gh"], calls: calls)

        #expect(await cli.locate() == .found(Self.intelHomebrew))
        #expect(calls.value.isEmpty)
    }

    @Test func theLoginShellsPathIsTheLastResort() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(
            executables: ["/Users/me/.local/bin/gh"],
            calls: calls,
            answer: loginPath("/usr/bin:/Users/me/.local/bin:/bin")
        )

        #expect(await cli.locate() == .found(URL(fileURLWithPath: "/Users/me/.local/bin/gh")))
        #expect(calls.value == [Call(executable: Self.loginShell, arguments: ["-l", "-c", "/usr/bin/printenv PATH"], environment: [:])])
    }

    @Test func nothingAnywhereIsNotFound() async {
        let cli = cli(answer: loginPath("/usr/bin:/bin"))

        #expect(await cli.locate() == .notFound)
    }

    @Test func aLoginShellThatFailsOrHangsIsNotFound() async {
        struct TimedOut: Error {}
        #expect(await cli(answer: { _, _ in throw TimedOut() }).locate() == .notFound)
        #expect(await cli(answer: { _, _ in ProcessOutput(status: 1, standardError: "zsh: bad profile") }).locate() == .notFound)
    }

    @Test func detectionIgnoresTheCustomPath() async {
        let cli = cli(customPath: "/Users/me/bin/gh", executables: ["/Users/me/bin/gh", Self.homebrew.path])

        #expect(await cli.detect() == .found(Self.homebrew))
    }

    // MARK: - Checking the connection

    @Test func aWorkingGhReportsItsPathVersionAccountAndHost() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.homebrew.path], calls: calls) { _, arguments in
            switch arguments {
            case ["--version"]:
                ProcessOutput(standardOutput: "gh version 2.62.0 (2024-11-14)\nhttps://github.com/cli/cli/releases/tag/v2.62.0\n")
            case ["api", "user"]:
                ProcessOutput(standardOutput: #"{"login":"octocat","html_url":"https://github.com/octocat","id":1}"#)
            default:
                ProcessOutput(status: 1)
            }
        }

        #expect(await cli.check() == .connected(Connection(
            tool: Self.homebrew,
            version: "2.62.0 (2024-11-14)",
            account: "octocat",
            host: "github.com"
        )))
        #expect(calls.value.map(\.executable) == [Self.homebrew, Self.homebrew])
        // gh runs with Homebrew on its PATH, so it finds git and credential helpers from a Dock launch.
        #expect(calls.value.allSatisfy { $0.environment["PATH"]?.hasPrefix("/opt/homebrew/bin:") == true })
    }

    @Test func anEnterpriseLoginReportsItsHost() async {
        let cli = cli(executables: [Self.homebrew.path]) { _, arguments in
            arguments == ["--version"]
                ? ProcessOutput(standardOutput: "gh version 2.62.0 (2024-11-14)\n")
                : ProcessOutput(standardOutput: #"{"login":"me","html_url":"https://ghe.example.com/me"}"#)
        }

        guard case .connected(let connection) = await cli.check() else {
            Issue.record("Expected a connection")
            return
        }
        #expect(connection.host == "ghe.example.com")
    }

    @Test func aFailingCommandReportsGhsOwnErrorText() async {
        let cli = cli(executables: [Self.homebrew.path]) { _, arguments in
            arguments == ["--version"]
                ? ProcessOutput(standardOutput: "gh version 2.62.0 (2024-11-14)\n")
                : ProcessOutput(status: 4, standardError: "To get started with GitHub CLI, please run:  gh auth login\n")
        }

        #expect(await cli.check() == .failed(CommandFailure(
            tool: Self.homebrew,
            command: "gh api user",
            message: "To get started with GitHub CLI, please run:  gh auth login"
        )))
    }

    @Test func aGhThatWontRunReportsWhy() async {
        struct Refused: Error, LocalizedError {
            var errorDescription: String? { "Bad CPU type in executable." }
        }
        let cli = cli(executables: [Self.homebrew.path]) { _, _ in throw Refused() }

        #expect(await cli.check() == .failed(CommandFailure(
            tool: Self.homebrew,
            command: "gh --version",
            message: "Bad CPU type in executable."
        )))
    }

    @Test func aMissingGhIsUnavailableWithoutRunningIt() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(calls: calls, answer: loginPath("/usr/bin:/bin"))

        #expect(await cli.check() == .unavailable(.notFound))
        #expect(calls.value.map(\.executable) == [Self.loginShell])
    }

    @Test func anInvalidCustomPathMakesTheCheckFail() async {
        let cli = cli(customPath: "/nope/gh", executables: [Self.homebrew.path])

        #expect(await cli.check() == .unavailable(.customPathNotFound("/nope/gh")))
    }

    // MARK: - Checking the repository

    private static let worktree = URL(fileURLWithPath: "/Users/me/workflows/1/worktree")

    /// A logged-in `gh` whose `gh repo view` answers with `repoView`.
    private func loggedIn(
        calls: LockIsolated<[Call]> = LockIsolated([]),
        repoView: ProcessOutput
    ) -> GitHubCLI {
        cli(executables: [Self.homebrew.path], calls: calls) { _, arguments in
            switch arguments.first {
            case "--version": ProcessOutput(standardOutput: "gh version 2.62.0 (2024-11-14)\n")
            case "api": ProcessOutput(standardOutput: #"{"login":"octocat","html_url":"https://github.com/octocat"}"#)
            case "repo": repoView
            default: ProcessOutput(status: 1)
            }
        }
    }

    @Test(arguments: ["ADMIN", "MAINTAIN", "WRITE"])
    func anAccountThatCanWriteToTheRepositoryIsUsable(permission: String) async {
        let calls = LockIsolated<[Call]>([])
        let cli = loggedIn(calls: calls, repoView: ProcessOutput(standardOutput: #"{"viewerPermission":"\#(permission)"}"#))

        let check = await cli.checkRepository(at: Self.worktree)

        #expect(check == .usable)
        #expect(check.isUsable)
        // The repository is the one checked out in the worktree, so gh runs there.
        let repoView = calls.value.last
        #expect(repoView?.arguments == ["repo", "view", "--json", "viewerPermission"])
        #expect(repoView?.directory == Self.worktree)
    }

    @Test(arguments: ["TRIAGE", "READ", ""])
    func anAccountThatCantWriteToTheRepositoryIsNotUsable(permission: String) async {
        let cli = loggedIn(repoView: ProcessOutput(standardOutput: #"{"viewerPermission":"\#(permission)"}"#))

        let check = await cli.checkRepository(at: Self.worktree)

        #expect(check == .readOnly(permission: permission))
        #expect(!check.isUsable)
    }

    @Test func aRepositoryGhCantSeeIsNotUsable() async {
        let cli = loggedIn(repoView: ProcessOutput(
            status: 1, standardError: "none of the git remotes configured for this repository point to a known GitHub host\n"
        ))

        let check = await cli.checkRepository(at: Self.worktree)

        #expect(check == .failed(CommandFailure(
            tool: Self.homebrew,
            command: "gh repo view --json viewerPermission",
            message: "none of the git remotes configured for this repository point to a known GitHub host"
        )))
        #expect(!check.isUsable)
    }

    @Test func aGhThatIsntLoggedInIsNotUsableAndNeverLooksAtTheRepository() async {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.homebrew.path], calls: calls) { _, arguments in
            arguments == ["--version"]
                ? ProcessOutput(standardOutput: "gh version 2.62.0 (2024-11-14)\n")
                : ProcessOutput(status: 4, standardError: "To get started with GitHub CLI, please run:  gh auth login\n")
        }

        let check = await cli.checkRepository(at: Self.worktree)

        guard case .noConnection(.failed) = check else {
            Issue.record("Expected a failed connection, got \(check)")
            return
        }
        #expect(!calls.value.contains { $0.arguments.first == "repo" })
    }

    @Test func aMissingGhIsNotUsable() async {
        let cli = cli(answer: loginPath("/usr/bin:/bin"))

        let check = await cli.checkRepository(at: Self.worktree)

        #expect(check == .noConnection(.unavailable(.notFound)))
        #expect(!check.isUsable)
    }

    // MARK: - Creating a pull request

    @Test func createsARegularPullRequestInTheWorktreeAndReadsItsURL() async throws {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.homebrew.path], calls: calls) { _, _ in
            ProcessOutput(
                standardOutput: "https://github.com/acme/widgets/pull/42\n",
                standardError: "\nCreating pull request for feature into main in acme/widgets\n\n"
            )
        }

        let pullRequest = try await cli.createPullRequest(in: Self.worktree, title: "Add widgets", body: "The body.")

        #expect(pullRequest == PullRequest(number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!))
        #expect(calls.value.count == 1)
        // No `--draft`, and no `--web`: nothing opens in the browser.
        #expect(calls.value.first?.arguments == ["pr", "create", "--title", "Add widgets", "--body", "The body."])
        #expect(calls.value.first?.directory == Self.worktree)
    }

    @Test func aFailedCreateThrowsGhsOwnErrorText() async {
        let cli = cli(executables: [Self.homebrew.path]) { _, _ in
            ProcessOutput(status: 1, standardError: "a pull request for branch \"feature\" into branch \"main\" already exists\n")
        }

        await #expect(throws: PullRequestError.failed(CommandFailure(
            tool: Self.homebrew,
            command: "gh pr create",
            message: "a pull request for branch \"feature\" into branch \"main\" already exists"
        ))) {
            try await cli.createPullRequest(in: Self.worktree, title: "T", body: "B")
        }
    }

    @Test func anAnswerThatIsntAPullRequestURLFails() async {
        let cli = cli(executables: [Self.homebrew.path]) { _, _ in ProcessOutput(standardOutput: "done\n") }

        await #expect(throws: PullRequestError.self) {
            try await cli.createPullRequest(in: Self.worktree, title: "T", body: "B")
        }
    }

    @Test func aMissingGhCantCreate() async {
        let cli = cli(answer: loginPath("/usr/bin:/bin"))

        await #expect(throws: PullRequestError.unavailable(.notFound)) {
            try await cli.createPullRequest(in: Self.worktree, title: "T", body: "B")
        }
    }

    // MARK: - Finding a pull request

    @Test func findsTheBranchsPullRequestInTheWorktree() async throws {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.homebrew.path], calls: calls) { _, _ in
            ProcessOutput(standardOutput: #"{"number":42,"url":"https://github.com/acme/widgets/pull/42"}"#)
        }

        let pullRequest = try await cli.findPullRequest(in: Self.worktree)

        #expect(pullRequest == PullRequest(number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!))
        #expect(calls.value.first?.arguments == ["pr", "view", "--json", "number,url"])
        #expect(calls.value.first?.directory == Self.worktree)
    }

    @Test func aBranchWithNoPullRequestFindsNone() async throws {
        let cli = cli(executables: [Self.homebrew.path]) { _, _ in
            ProcessOutput(status: 1, standardError: "no pull requests found for branch \"feature\"\n")
        }

        #expect(try await cli.findPullRequest(in: Self.worktree) == nil)
    }

    @Test func aFailedLookupThrowsGhsOwnErrorText() async {
        let cli = cli(executables: [Self.homebrew.path]) { _, _ in
            ProcessOutput(status: 1, standardError: "error connecting to api.github.com\n")
        }

        await #expect(throws: PullRequestError.failed(CommandFailure(
            tool: Self.homebrew,
            command: "gh pr view --json number,url",
            message: "error connecting to api.github.com"
        ))) {
            try await cli.findPullRequest(in: Self.worktree)
        }
    }

    @Test func aMissingGhCantFind() async {
        let cli = cli(answer: loginPath("/usr/bin:/bin"))

        await #expect(throws: PullRequestError.unavailable(.notFound)) {
            try await cli.findPullRequest(in: Self.worktree)
        }
    }

    // MARK: - A pull request's status

    private static let pullRequestURL = URL(string: "https://github.com/acme/widgets/pull/42")!

    /// An Actions check run as `gh pr view --json statusCheckRollup` prints it.
    private static func checkRun(_ status: String, _ conclusion: String = "") -> String {
        #"{"__typename":"CheckRun","name":"build","workflowName":"CI","status":"\#(status)","conclusion":"\#(conclusion)","detailsUrl":"https://github.com/acme/widgets/actions/runs/1"}"#
    }

    /// A commit status as `gh pr view --json statusCheckRollup` prints it.
    private static func statusContext(_ state: String) -> String {
        #"{"__typename":"StatusContext","context":"ci/circleci","state":"\#(state)","targetUrl":"https://circleci.com/1"}"#
    }

    private static func view(state: String, checks: [String]) -> String {
        #"{"state":"\#(state)","statusCheckRollup":[\#(checks.joined(separator: ","))]}"#
    }

    @Test func anOpenPullRequestWithNoChecksConfiguredIsPassing() {
        #expect(PullRequestStatus(viewOutput: Self.view(state: "OPEN", checks: [])) == .passing)
        #expect(PullRequestStatus(viewOutput: #"{"state":"OPEN","statusCheckRollup":null}"#) == .passing)
    }

    @Test func anOpenPullRequestWhoseChecksAllPassIsPassing() {
        let output = Self.view(state: "OPEN", checks: [
            Self.checkRun("COMPLETED", "SUCCESS"),
            Self.checkRun("COMPLETED", "SKIPPED"),
            Self.checkRun("COMPLETED", "NEUTRAL"),
            Self.statusContext("SUCCESS"),
        ])

        #expect(PullRequestStatus(viewOutput: output) == .passing)
    }

    @Test(arguments: [
        GitHubCLITests.checkRun("QUEUED"),
        GitHubCLITests.checkRun("IN_PROGRESS"),
        GitHubCLITests.checkRun("WAITING"),
        GitHubCLITests.checkRun("PENDING"),
        GitHubCLITests.statusContext("PENDING"),
        GitHubCLITests.statusContext("EXPECTED"),
    ])
    func anOpenPullRequestWithAPendingCheckHasChecksRunning(pending: String) {
        let output = Self.view(state: "OPEN", checks: [Self.checkRun("COMPLETED", "SUCCESS"), pending])

        #expect(PullRequestStatus(viewOutput: output) == .checksRunning)
    }

    @Test(arguments: [
        GitHubCLITests.checkRun("COMPLETED", "FAILURE"),
        GitHubCLITests.checkRun("COMPLETED", "CANCELLED"),
        GitHubCLITests.checkRun("COMPLETED", "TIMED_OUT"),
        GitHubCLITests.checkRun("COMPLETED", "ACTION_REQUIRED"),
        GitHubCLITests.checkRun("COMPLETED", "STARTUP_FAILURE"),
        GitHubCLITests.statusContext("FAILURE"),
        GitHubCLITests.statusContext("ERROR"),
    ])
    func anOpenPullRequestWithAFailingCheckIsFailingEvenWhileOthersRun(failing: String) {
        let output = Self.view(state: "OPEN", checks: [Self.checkRun("IN_PROGRESS"), failing])

        #expect(PullRequestStatus(viewOutput: output) == .failing)
    }

    @Test func aMergedOrClosedPullRequestIgnoresItsChecks() {
        let failing = [Self.checkRun("COMPLETED", "FAILURE")]

        #expect(PullRequestStatus(viewOutput: Self.view(state: "MERGED", checks: failing)) == .merged)
        #expect(PullRequestStatus(viewOutput: Self.view(state: "CLOSED", checks: failing)) == .closed)
        #expect(PullRequestStatus.merged.isFinal)
        #expect(PullRequestStatus.closed.isFinal)
        #expect(!PullRequestStatus.passing.isFinal)
    }

    @Test func anAnswerThatIsntAStatusReadsAsNone() {
        #expect(PullRequestStatus(viewOutput: "") == nil)
        #expect(PullRequestStatus(viewOutput: #"{"state":"DRAFT","statusCheckRollup":[]}"#) == nil)
    }

    @Test func asksGhForThePullRequestsStateAndChecksByURL() async throws {
        let calls = LockIsolated<[Call]>([])
        let cli = cli(executables: [Self.homebrew.path], calls: calls) { _, _ in
            ProcessOutput(standardOutput: Self.view(state: "OPEN", checks: [Self.checkRun("IN_PROGRESS")]))
        }

        #expect(try await cli.status(of: Self.pullRequestURL) == .checksRunning)
        #expect(calls.value.first?.arguments == [
            "pr", "view", "https://github.com/acme/widgets/pull/42", "--json", "state,statusCheckRollup",
        ])
    }

    @Test func aFailedStatusLookupThrowsGhsOwnErrorText() async {
        let cli = cli(executables: [Self.homebrew.path]) { _, _ in
            ProcessOutput(status: 1, standardError: "error connecting to api.github.com\n")
        }

        await #expect(throws: PullRequestError.failed(CommandFailure(
            tool: Self.homebrew,
            command: "gh pr view --json state,statusCheckRollup",
            message: "error connecting to api.github.com"
        ))) {
            try await cli.status(of: Self.pullRequestURL)
        }
    }

    @Test func aMissingGhHasNoStatus() async {
        let cli = cli(answer: loginPath("/usr/bin:/bin"))

        await #expect(throws: PullRequestError.unavailable(.notFound)) {
            try await cli.status(of: Self.pullRequestURL)
        }
    }

    // MARK: - What a repository check means for the user

    @Test func aUsableRepositoryHasNoProblem() {
        #expect(RepositoryCheck.usable.problem == nil)
    }

    @Test(arguments: [
        RepositoryCheck.noConnection(.unavailable(.notFound)),
        .noConnection(.failed(CommandFailure(
            tool: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), command: "gh api user", message: "gh auth login"
        ))),
        .failed(CommandFailure(
            tool: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), command: "gh repo view --json viewerPermission",
            message: "not found"
        )),
        .readOnly(permission: "READ"),
    ])
    func aRepositoryThatIsntUsableSaysWhy(check: RepositoryCheck) {
        #expect(check.problem?.isEmpty == false)
    }

    // MARK: - The live runner

    @Test func theLiveRunnerEndsAProcessThatOutlivesItsTimeout() async {
        let runner = ProcessRunner.live(timeout: .milliseconds(200))
        let started = ContinuousClock.now

        await #expect(throws: ProcessTimedOut.self) {
            try await runner.run(URL(fileURLWithPath: "/bin/sleep"), ["30"], [:], nil)
        }
        #expect(ContinuousClock.now - started < .seconds(10))
    }

    @Test func theLiveRunnerCollectsOutputAndStatus() async throws {
        let output = try await ProcessRunner.live().run(
            URL(fileURLWithPath: "/bin/sh"), ["-c", "echo out; echo err >&2; exit 3"], [:], nil
        )

        #expect(output == ProcessOutput(status: 3, standardOutput: "out\n", standardError: "err\n"))
    }

    @Test func theLiveRunnerRunsInTheDirectoryItIsGiven() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "GitHubCLITests-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        try Data().write(to: directory.appending(path: "marker"))

        let output = try await ProcessRunner.live().run(URL(fileURLWithPath: "/bin/ls"), [], [:], directory)

        #expect(output.standardOutput == "marker\n")
    }
}
