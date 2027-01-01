import Clocks
import Dependencies
import Foundation
import PullRequests
import SQLiteData
import Store
import Testing

@testable import WorkflowContainer

@Suite("Pull request header")
struct PullRequestHeaderTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test
    @MainActor
    func thePullRequestStoredOnTheWorkflowReachesTheHeader() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PullRequestHeaderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let model = WorkflowContainerModel(
            data: WorkflowWindowData(id: id, directory: root.appending(component: id.uuidString), repoPath: "/repo")
        )
        let database = try #require(model.database)
        try await database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: id, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        try await model.$workflowRow.load()

        // No pull request yet: no header.
        #expect(model.pullRequestURL == nil)

        try database.setPullRequest(
            workflowID: id, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!, now: fixedDate
        )
        try await model.$workflowRow.load()

        #expect(model.pullRequestURL == URL(string: "https://github.com/acme/widgets/pull/42"))
    }

    @Test
    @MainActor
    func validateWarnsWhenThePullRequestCantBeOpenedFromTheAppUntilOneIsStored() async throws {
        let root = FileManager.default.temporaryDirectory
            .appendingPathComponent("PullRequestHeaderTests-\(UUID().uuidString)", isDirectory: true)
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        // The Validate check runs only against a worktree that exists.
        try FileManager.default.createDirectory(at: workflowWorktree(in: directory), withIntermediateDirectories: true)
        let model = withDependencies {
            $0.pullRequestClient.checkRepository = { @Sendable _ in .noConnection(.unavailable(.notFound)) }
        } operation: {
            WorkflowContainerModel(data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo"))
        }
        let database = try #require(model.database)
        try await database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: id, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        try await model.$workflowRow.load()

        // Before the check has answered, nothing to warn about.
        #expect(model.pullRequestWarning(phase: .validate) == nil)

        await model.validateModel?.checkRepository()

        #expect(model.pullRequestWarning(phase: .validate) == "The GitHub CLI (gh) couldn't be found.")
        #expect(model.pullRequestWarning(phase: .execute) == nil)

        // A stored pull request takes the header over.
        try database.setPullRequest(
            workflowID: id, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!, now: fixedDate
        )
        try await model.$workflowRow.load()

        #expect(model.pullRequestWarning(phase: .validate) == nil)
    }

    // MARK: - Status

    private static let pullRequestURL = URL(string: "https://github.com/acme/widgets/pull/42")!

    /// A Workflow whose row has a pull request stored, with `status` answering every status fetch and
    /// `clock` timing the polls.
    @MainActor
    private func modelWithPullRequest(
        root: URL,
        clock: TestClock<Duration>,
        status: @escaping @Sendable (URL) async throws -> PullRequestStatus
    ) async throws -> WorkflowContainerModel {
        let id = UUID(0)
        let model = withDependencies {
            $0.continuousClock = clock
            $0.pullRequestClient.status = status
        } operation: {
            WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: root.appending(component: id.uuidString), repoPath: "/repo")
            )
        }
        let database = try #require(model.database)
        try await database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: id, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        try database.setPullRequest(workflowID: id, number: 42, url: Self.pullRequestURL, now: fixedDate)
        try await model.$workflowRow.load()
        return model
    }

    private static func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("PullRequestHeaderTests-\(UUID().uuidString)", isDirectory: true)
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func theStatusIsFetchedAtOnceThenEveryMinuteUntilThePullRequestIsMerged() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let answers = LockIsolated<[PullRequestStatus]>([.checksRunning, .failing, .merged])
        let fetched = LockIsolated<[URL]>([])
        let model = try await modelWithPullRequest(root: root, clock: clock) { url in
            fetched.withValue { $0.append(url) }
            return answers.withValue { $0.removeFirst() }
        }

        // Unknown until the first fetch answers.
        #expect(model.pullRequestStatus == nil)

        let poll = Task { await model.pollPullRequestStatus() }
        await Self.waitUntil { model.pullRequestStatus == .checksRunning }
        #expect(fetched.value == [Self.pullRequestURL])

        #expect(await Self.advance(clock, until: { model.pullRequestStatus == .failing }) == .seconds(60))
        #expect(await Self.advance(clock, until: { model.pullRequestStatus == .merged }) == .seconds(60))

        // Merged: the poll ends on its own, and nothing more is fetched.
        await poll.value
        await clock.advance(by: .seconds(600))
        #expect(fetched.value.count == 3)
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aClosedPullRequestIsNeverFetchedAgain() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fetches = LockIsolated(0)
        let model = try await modelWithPullRequest(root: root, clock: TestClock()) { _ in
            fetches.withValue { $0 += 1 }
            return .closed
        }

        await model.pollPullRequestStatus()
        #expect(model.pullRequestStatus == .closed)

        // The window shown again, or a push: a fresh poll finds the status final and fetches nothing.
        await model.pollPullRequestStatus()
        #expect(fetches.value == 1)
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aFailedFetchMakesTheStatusUnknownAndKeepsThePullRequest() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        struct Offline: Error {}
        let clock = TestClock()
        let answers = LockIsolated<[PullRequestStatus?]>([.passing, nil, .passing])
        let model = try await modelWithPullRequest(root: root, clock: clock) { _ in
            guard let answer = answers.withValue({ $0.removeFirst() }) else { throw Offline() }
            return answer
        }

        let poll = Task { await model.pollPullRequestStatus() }
        await Self.waitUntil { model.pullRequestStatus == .passing }

        #expect(await Self.advance(clock, until: { model.pullRequestStatus == nil }) == .seconds(60))
        #expect(model.pullRequestURL == Self.pullRequestURL)

        // A failure doesn't stop the polling: the next fetch that answers shows the status again.
        #expect(await Self.advance(clock, until: { model.pullRequestStatus == .passing }) == .seconds(60))
        poll.cancel()
        await poll.value
    }

    @Test(.timeLimit(.minutes(1)))
    @MainActor
    func aCancelledPollFetchesNothingMore() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let clock = TestClock()
        let fetches = LockIsolated(0)
        let model = try await modelWithPullRequest(root: root, clock: clock) { _ in
            fetches.withValue { $0 += 1 }
            return .passing
        }

        let poll = Task { await model.pollPullRequestStatus() }
        await Self.waitUntil { model.pullRequestStatus == .passing }

        // The window hidden: the view cancels the poll.
        poll.cancel()
        await poll.value
        await clock.advance(by: .seconds(600))

        #expect(fetches.value == 1)
        // The last status stays on show until the window is visible again and the next poll fetches.
        #expect(model.pullRequestStatus == .passing)
    }

    @Test
    @MainActor
    func noPullRequestStoredFetchesNothing() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let fetches = LockIsolated(0)
        let model = withDependencies {
            $0.continuousClock = TestClock()
            $0.pullRequestClient.status = { @Sendable _ in
                fetches.withValue { $0 += 1 }
                return .passing
            }
        } operation: {
            WorkflowContainerModel(
                data: WorkflowWindowData(id: UUID(0), directory: root.appending(component: "workflow"), repoPath: "/repo")
            )
        }

        await model.pollPullRequestStatus()

        #expect(fetches.value == 0)
        #expect(model.pullRequestStatus == nil)
    }

    /// Advances `clock` a second at a time until `condition` holds, letting the poll run after each step,
    /// and returns how far it advanced.
    @MainActor
    private static func advance(_ clock: TestClock<Duration>, until condition: @MainActor () -> Bool) async -> Duration {
        let start = clock.now
        for _ in 0..<300 {
            for _ in 0..<20 { await Task.yield() }
            if condition() { return start.duration(to: clock.now) }
            await clock.advance(by: .seconds(1))
        }
        Issue.record("Condition never held")
        return start.duration(to: clock.now)
    }

    /// Polls `condition`, yielding between checks so the poll can make progress.
    @MainActor
    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
        Issue.record("Condition never held")
    }
}
