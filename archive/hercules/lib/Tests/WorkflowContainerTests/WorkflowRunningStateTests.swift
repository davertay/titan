import Agent
import Clocks
import Dependencies
import Foundation
import Observation
import SQLiteData
import Store
import Testing
import Validate

@testable import Allocate
@testable import Chat
@testable import Design
@testable import Execute
@testable import WorkflowContainer

/// The Workflow's single aggregate running state: ``WorkflowContainerModel/isRunning`` is the OR of all
/// four Phases' running signals, and flips as any one of them enters or leaves its running state.
@MainActor
@Suite("Workflow running state")
struct WorkflowRunningStateTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test("A chat Phase mid-Turn makes the Workflow running, and quiescing returns it to idle")
    func chatPhaseBusyDrivesAggregate() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let model = Self.makeModel(id: UUID(0), root: root)
        let design = try #require(model.designModel)
        let allocate = try #require(model.allocateModel)

        #expect(model.isIdle)
        #expect(!model.isRunning)

        // Each chat Phase's `isBusy` reflects its engine's run flag; flipping any one flips the aggregate.
        for engine in [design.engine, allocate.engine] {
            engine.isRunning = true
            #expect(model.isRunning)
            #expect(!model.isIdle)
            engine.isRunning = false
            #expect(model.isIdle)
        }
    }

    @Test("An in-flight Execute run makes the Workflow running until it stops")
    func executeRunDrivesAggregate() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        // The run loop and its behind-the-scenes Store writes read dependencies at call time, so the whole
        // run lives inside the scope that overrides them.
        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // The run hangs on a cancellable sleep so the Phase stays running until we stop it.
            $0.agentClient.start = { @Sendable _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            $0.agentClient.send = { @Sendable _ in throw CancellationError() }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let execute = try #require(model.executeModel)
            let database = try #require(model.database)
            try Self.seedReadyIssue(database, workflowID: id)
            try await execute.$issues.load()

            #expect(model.isIdle)

            execute.start()
            await Self.waitUntil { execute.isRunning }
            #expect(model.isRunning)
            #expect(!model.isIdle)

            execute.cancelRun()
            await execute.runTask.value?.value
            #expect(model.isIdle)
        }
    }

    @Test("A running Validate review makes the Workflow running until it stops")
    func validateReviewDrivesAggregate() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        // A review writes its status through the Store, which reads dependencies at call time, so the whole
        // run lives inside the scope that overrides them.
        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.agentClient.start = { @Sendable _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            try Self.seedWorkflow(database, workflowID: id)

            #expect(model.isIdle)

            validate.run(.codeQuality)
            await Self.waitUntil { validate.isBusy }
            #expect(model.isRunning)
            #expect(!model.isIdle)

            validate.cancelAll()
            await Self.waitUntil { !validate.isBusy }
            #expect(model.isIdle)
        }
    }

    @Test("stopAll cancels in-flight work across every Phase, returning the Workflow to idle")
    func stopAllCancelsEveryPhase() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        // Every Phase's agent and its Store writes read dependencies at call time, so all the in-flight
        // work lives inside the scope that overrides them.
        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // Each started agent hangs on a cancellable sleep so its Phase stays running until stopAll.
            $0.agentClient.start = { @Sendable _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            $0.agentClient.send = { @Sendable _ in throw CancellationError() }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let design = try #require(model.designModel)
            let execute = try #require(model.executeModel)
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            try Self.seedReadyIssue(database, workflowID: id)
            try await execute.$issues.load()

            #expect(model.isIdle)

            // Light up a chat Phase mid-Turn, the Execute run loop, and a Validate Persona at once.
            design.engine.draftText = "design something"
            design.engine.submit()
            execute.start()
            validate.run(.codeQuality)
            await Self.waitUntil { execute.isRunning && validate.isBusy }
            #expect(model.isRunning)
            #expect(!model.isIdle)

            // One press stops everything across all four Phases.
            model.stopAll()
            await design.engine.runTask?.value
            await execute.runTask.value?.value
            await Self.waitUntil { model.isIdle }
            #expect(model.isIdle)
        }
    }

    @Test("An Open Session Turn makes the Workflow running and in flight, and stopAll brings it down")
    func openSessionTurnDrivesAggregateAndStopAll() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // The sheet's Turn hangs on a cancellable sleep so it stays in flight until stopAll.
            $0.agentClient.send = { @Sendable request in
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let execute = try #require(model.executeModel)
            let database = try #require(model.database)
            try Self.seedIssueWithSession(database, workflowID: id, status: "failed")
            let issue = try #require(try await database.read { db in try IssueRow.fetchOne(db) })

            execute.openSession(for: issue)
            let engine = try #require(execute.openSession?.engine)
            engine.draftText = "you forgot to commit"
            engine.submit()
            #expect(model.isRunning)
            #expect(model.hasWorkInFlight)

            model.stopAll()
            await engine.runTask?.value
            #expect(model.isIdle)
            #expect(!model.hasWorkInFlight)
        }
    }

    @Test("A Persona's Open Session Turn makes the Workflow running and in flight, and stopAll brings it down")
    func personaOpenSessionTurnDrivesAggregateAndStopAll() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // The sheet's Turn hangs on a cancellable sleep so it stays in flight until stopAll.
            $0.agentClient.send = { @Sendable request in
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            try Self.seedReviewWithSession(database, workflowID: id)
            await validate.refresh()

            validate.openSession(for: .codeQuality)
            let engine = try #require(validate.openSession?.engine)
            engine.draftText = "propose a fix for that"
            engine.submit()
            #expect(model.isRunning)
            #expect(model.hasWorkInFlight)

            model.stopAll()
            await engine.runTask?.value
            #expect(model.isIdle)
            #expect(!model.hasWorkInFlight)
        }
    }

    /// A stop clears the toolbar's Stop at once, as for the other Phases, while the window close and the
    /// app quit keep waiting on the Turn until it has wholly come down.
    @Test("A stopped Persona Open Session Turn still unwinding leaves the Workflow idle but in flight")
    func stoppedPersonaOpenSessionTurnStaysInFlight() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        let clock = TestClock()
        let delivered = LockIsolated<Answer?>(nil)

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.continuousClock = clock
            $0.agentClient.send = { @Sendable request in
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([Question(header: "Go", question: "Go on?")])
                delivered.setValue(answer)
                // The agent carries on until `session/cancel` tears the Turn down.
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            try Self.seedReviewWithSession(database, workflowID: id)
            await validate.refresh()

            validate.openSession(for: .codeQuality)
            let engine = try #require(validate.openSession?.engine)
            engine.draftText = "look again at the naming"
            engine.submit()
            await Self.waitUntil { engine.pendingQuestion != nil }

            model.stopAll()
            await Self.waitUntil { delivered.value == .cancelled }
            #expect(!model.isRunning)
            #expect(model.hasWorkInFlight)

            await clock.advance(by: ChatEngine.declinedQuestionGrace)
            await engine.stopTask?.value
            await engine.runTask?.value
            #expect(!model.hasWorkInFlight)
        }
    }

    // MARK: - Execute ⇄ Validate exclusivity

    @Test("Execute's Open Session is disabled while a Persona reviews, and enabled once none is")
    func personaReviewLocksExecuteOpenSession() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // The review hangs on a cancellable sleep so the Persona stays reviewing until stopped.
            $0.agentClient.start = { @Sendable _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let execute = try #require(model.executeModel)
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            try Self.seedIssueWithSession(database, workflowID: id, status: "failed")
            let issue = try #require(try await database.read { db in try IssueRow.fetchOne(db) })

            #expect(execute.canOpenSession(for: issue))

            // The Execute inspector hears a review start without anything of its own changing.
            let changed = LockIsolated(false)
            withObservationTracking {
                _ = execute.canOpenSession(for: issue)
            } onChange: {
                changed.setValue(true)
            }
            validate.run(.codeQuality)
            #expect(changed.value)
            #expect(!execute.canOpenSession(for: issue))
            execute.openSession(for: issue)
            #expect(execute.openSession == nil)

            validate.cancelAll()
            await Self.waitUntil { !validate.isBusy }
            #expect(execute.canOpenSession(for: issue))
        }
    }

    @Test("An Execute sheet Turn locks Validate's Run, Open Pull Request and Open Session until it ends")
    func executeSheetTurnLocksValidate() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // The sheet's Turn hangs on a cancellable sleep so it stays in flight until stopped.
            $0.agentClient.send = { @Sendable request in
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let execute = try #require(model.executeModel)
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            // A done Issue, so the Phase is complete and the pull request can be opened.
            try Self.seedIssueWithSession(database, workflowID: id, status: "done")
            try Self.seedReviewWithSession(database, workflowID: id)
            await validate.refresh()
            let issue = try #require(try await database.read { db in try IssueRow.fetchOne(db) })

            #expect(validate.canRun(.codeQuality))
            #expect(validate.canOpenPullRequest)
            #expect(validate.canOpenSession(for: .codeQuality))

            execute.openSession(for: issue)
            let engine = try #require(execute.openSession?.engine)
            engine.draftText = "tweak the copy"
            engine.submit()

            #expect(!validate.canRun(.codeQuality))
            #expect(!validate.canOpenPullRequest)
            #expect(!validate.canOpenSession(for: .codeQuality))
            validate.run(.codeQuality)
            #expect(!validate.isBusy)
            validate.openSession(for: .codeQuality)
            #expect(validate.openSession == nil)

            execute.cancel()
            await engine.runTask?.value
            #expect(validate.canRun(.codeQuality))
            #expect(validate.canOpenPullRequest)
            #expect(validate.canOpenSession(for: .codeQuality))
        }
    }

    @Test("A Validate sheet Turn leaves Execute's Run and Open Session as they were")
    func validateSheetTurnLeavesExecuteAlone() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let directory = root.appending(component: id.uuidString)
        try FileManager.default.createDirectory(
            at: workflowWorktree(in: directory), withIntermediateDirectories: true
        )

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            // The sheet's Turn hangs on a cancellable sleep so it stays in flight until stopped.
            $0.agentClient.send = { @Sendable request in
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        } operation: {
            let model = WorkflowContainerModel(
                data: WorkflowWindowData(id: id, directory: directory, repoPath: "/repo")
            )
            let execute = try #require(model.executeModel)
            let validate = try #require(model.validateModel)
            let database = try #require(model.database)
            try Self.seedIssueWithSession(database, workflowID: id, status: "failed")
            try Self.seedReviewWithSession(database, workflowID: id)
            try await execute.$issues.load()
            await validate.refresh()
            let issue = try #require(try await database.read { db in try IssueRow.fetchOne(db) })

            #expect(execute.canRun)
            #expect(execute.canOpenSession(for: issue))

            validate.openSession(for: .codeQuality)
            let engine = try #require(validate.openSession?.engine)
            engine.draftText = "propose a fix for that"
            engine.submit()
            #expect(engine.hasTurnInFlight)

            #expect(execute.canRun)
            #expect(execute.canOpenSession(for: issue))

            validate.cancelAll()
            await engine.runTask?.value
        }
    }

    // MARK: - Helpers

    private static func seedReviewWithSession(_ database: any DatabaseWriter, workflowID: UUID) throws {
        try seedWorkflow(database, workflowID: workflowID)
        let sessionID = UUID()
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/worktree",
                    mode: AgentMode.readOnly.rawValue, kind: SessionKind.validate.rawValue, issueNumber: nil,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try ReviewRow.insert {
                ReviewRow(
                    id: UUID(), workflowID: workflowID, kind: "code-quality", status: "reviewed",
                    summary: "The code reads cleanly.", sessionID: sessionID,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func seedIssueWithSession(
        _ database: any DatabaseWriter, workflowID: UUID, status: String
    ) throws {
        try seedWorkflow(database, workflowID: workflowID)
        try database.write { db in
            try IssueRow.insert {
                IssueRow(
                    id: UUID(), workflowID: workflowID, number: 1, title: "Issue 1",
                    body: "Implement 1.", dependencies: [], status: status,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(), workflowID: workflowID, worktreePath: "/worktree", mode: "write",
                    kind: SessionKind.execute.rawValue, issueNumber: 1,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    /// Polls `condition`, yielding between checks so the MainActor run task can make progress.
    private static func waitUntil(_ condition: @MainActor () -> Bool) async {
        for _ in 0..<10_000 {
            if condition() { return }
            await Task.yield()
        }
    }

    private static func makeModel(id: UUID, root: URL) -> WorkflowContainerModel {
        withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = fixedDate
        } operation: {
            WorkflowContainerModel(
                data: WorkflowWindowData(
                    id: id,
                    directory: root.appending(component: id.uuidString),
                    repoPath: "/repo"
                )
            )
        }
    }

    private static func seedWorkflow(_ database: any DatabaseWriter, workflowID: UUID) throws {
        try database.write { db in
            try WorkflowRow.upsert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
    }

    private static func seedReadyIssue(_ database: any DatabaseWriter, workflowID: UUID) throws {
        try seedWorkflow(database, workflowID: workflowID)
        try database.write { db in
            try IssueRow.insert {
                IssueRow(
                    id: UUID(), workflowID: workflowID, number: 1, title: "Issue 1",
                    body: "Implement 1.", dependencies: [], status: "new",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkflowRunningStateTests-\(UUID().uuidString)", isDirectory: true)
    }
}
