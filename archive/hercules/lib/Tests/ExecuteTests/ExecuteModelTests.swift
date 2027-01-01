import Agent
import Clocks
import Dependencies
import Foundation
import IssueGraph
import SQLiteData
import Store
import Testing

@testable import Chat
@testable import Execute

private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

@MainActor
@Suite("ExecuteModel")
struct ExecuteModelTests {

    @Test("Starts empty before any Issues are loaded")
    func startsEmpty() throws {
        let database = try Self.makeDatabase()
        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: UUID(0), database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        #expect(model.isEmpty)
        #expect(model.nodes.isEmpty)
    }

    @Test("Observes the Workflow's committed Issues and projects them into a laid-out DAG")
    func observesIssuesAndProjectsDAG() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seed(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        try await model.$issues.load()

        #expect(!model.isEmpty)
        #expect(model.nodes.count == 3)

        let byNumber = model.nodesByNumber
        // #1 is a root → ready; #2 depends on the not-done #1 → pending; #3 likewise.
        #expect(byNumber[1]?.status == .ready)
        #expect(byNumber[2]?.status == .pending)
        // The layout places the root above its dependents.
        let layout = Dictionary(uniqueKeysWithValues: model.layoutNodes.map { ($0.id, $0) })
        #expect(layout[1]?.y == 0)
        #expect(layout[2]?.y == 1)
        #expect(layout[3]?.y == 2)
    }

    @Test("Excludes soft-deleted Issues")
    func excludesSoftDeletedIssues() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seed(database, workflowID: workflowID)
        try await database.write { db in
            try IssueRow
                .where { $0.workflowID.eq(workflowID) && $0.number.eq(3) }
                .update { $0.isDeleted = true }
                .execute(db)
        }

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        try await model.$issues.load()

        #expect(model.nodes.count == 2)
        #expect(model.nodesByNumber[3] == nil)
    }

    @Test("Reports a healthy worktree when the directory exists on disk")
    func worktreePresent() throws {
        let database = try Self.makeDatabase()
        let worktree = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExecuteWorktree-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: worktree, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: worktree) }

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: UUID(0), database: database,
                worktree: worktree,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        #expect(!model.worktreeMissing)
        #expect(model.worktreeMessage == nil)
    }

    @Test("Surfaces a missing-worktree error when the directory is absent (e.g. externally pruned)")
    func worktreeMissing() throws {
        let database = try Self.makeDatabase()
        let worktree = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExecuteWorktree-\(UUID().uuidString)", isDirectory: true)

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: UUID(0), database: database,
                worktree: worktree,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        #expect(model.worktreeMissing)
        #expect(model.worktreeMessage?.contains(worktree.path) == true)
    }

    @Test("Resolves the last-turn answer for a done Issue, and nil for not-done or answerless Issues")
    func lastTurnAnswerResolvesForDoneIssuesOnly() throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
            // Every case gets a real execute run seeded, so the resolver's verdict turns on status and
            // the answer alone — not on missing data.
            try Self.seedRun(db, workflowID: workflowID, issueNumber: 1, finalAnswer: "All wired up.")
            try Self.seedRun(db, workflowID: workflowID, issueNumber: 2, finalAnswer: "Still going.")
            try Self.seedRun(db, workflowID: workflowID, issueNumber: 3, finalAnswer: nil)
            try Self.seedRun(db, workflowID: workflowID, issueNumber: 4, finalAnswer: "")
        }

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        func issue(_ number: Int, _ status: IssueRow.Status) -> IssueRow {
            IssueRow(id: UUID(), workflowID: workflowID, number: number, status: status.rawValue,
                     createdAt: fixedDate, updatedAt: fixedDate)
        }

        // Done with a non-empty answer → the answer surfaces.
        #expect(model.lastTurnAnswer(for: issue(1, .done)) == "All wired up.")
        // Not done (even with an answer) → nil; the failure/in-progress inspector is untouched.
        #expect(model.lastTurnAnswer(for: issue(2, .inProgress)) == nil)
        // Done but the run left no answer (nil, then empty) → nil, so the body-only inspector stands.
        #expect(model.lastTurnAnswer(for: issue(3, .done)) == nil)
        #expect(model.lastTurnAnswer(for: issue(4, .done)) == nil)
        // Done but never ran (no Session) → nil.
        #expect(model.lastTurnAnswer(for: issue(5, .done)) == nil)
    }

    // MARK: - Open Session

    @Test("Open Session is absent for an Issue without a Session, and opens the latest Session of one with")
    func openSessionNeedsASessionAndOpensTheLatest() throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .failed)
            try Self.seedIssue(db, workflowID: workflowID, number: 2, status: .failed)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 2, id: UUID(20))
            try Self.seedSession(
                db, workflowID: workflowID, issueNumber: 2, id: UUID(21),
                createdAt: fixedDate.addingTimeInterval(60)
            )
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID)

        // #1 failed before its first Turn, so there is no Session to show the button for.
        #expect(model.transcriptSession(for: Self.issue(1, workflowID: workflowID)) == nil)
        #expect(!model.canOpenSession(for: Self.issue(1, workflowID: workflowID)))
        model.openSession(for: Self.issue(1, workflowID: workflowID))
        #expect(model.openSession == nil)

        #expect(model.canOpenSession(for: Self.issue(2, workflowID: workflowID)))
        model.openSession(for: Self.issue(2, workflowID: workflowID))
        let open = try #require(model.openSession)
        #expect(open.id == Session.ID(rawValue: UUID(21)))
        #expect(open.engine.session?.id == Session.ID(rawValue: UUID(21)))
        #expect(open.title == "Issue #2 — Issue 2")
    }

    @Test("Open Session is disabled while a Turn holds the Issue's Session, and enabled once it lets go")
    func openSessionDisabledWhileSessionIsBusy() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .failed)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let subscriber = LockIsolated<AsyncStream<Set<Session.ID>>.Continuation?>(nil)
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.agentClient.busySessions = {
                let (stream, continuation) = AsyncStream<Set<Session.ID>>.makeStream()
                subscriber.setValue(continuation)
                return stream
            }
        }
        let issue = Self.issue(1, workflowID: workflowID)
        try await Self.eventually { subscriber.value != nil }

        // Another Session's Turn doesn't hold this one.
        subscriber.value?.yield([Session.ID(rawValue: UUID(99))])
        try await Task.sleep(for: .milliseconds(20))
        #expect(model.canOpenSession(for: issue))

        subscriber.value?.yield([Session.ID(rawValue: UUID(10))])
        try await Self.eventually { !model.canOpenSession(for: issue) }
        model.openSession(for: issue)
        #expect(model.openSession == nil)

        subscriber.value?.yield([])
        try await Self.eventually { model.canOpenSession(for: issue) }
        subscriber.value?.finish()
    }

    @Test("Open Session is disabled while the run loop is running, and enabled once it stops")
    func openSessionDisabledWhileRunLoopRuns() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .failed)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
            try Self.seedIssue(db, workflowID: workflowID, number: 2, status: .new)
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            // #2's run blocks until the loop is stopped.
            $0.agentClient.start = { @Sendable _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            $0.worktreeClient.headSHA = { @Sendable _ in "sha-1" }
        }
        let issue = Self.issue(1, workflowID: workflowID)

        model.start()
        try await Self.eventually { Self.status(database, workflowID: workflowID, number: 2) == .inProgress }
        #expect(!model.canOpenSession(for: issue))
        model.openSession(for: issue)
        #expect(model.openSession == nil)

        model.stop()
        await model.runTask.value?.value
        #expect(model.canOpenSession(for: issue))
    }

    @Test("Opening a Session reconciles a stale in-progress Issue to failed")
    func openingReconcilesStaleInProgress() throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .inProgress)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID)

        model.openSession(for: Self.issue(1, workflowID: workflowID))

        #expect(model.openSession != nil)
        #expect(Self.status(database, workflowID: workflowID, number: 1) == .failed)
    }

    /// The sheet's Turn resumes the Issue's Session attended, under its Skill and with the Workflow
    /// directory readable, and puts its question on the card. While it runs, Run, Retry and every
    /// dismissal are locked and the Phase reports it as running; the Issue's status is untouched
    /// throughout.
    @Test("A sheet Turn is attended, locks Run, Retry and Done while in flight, and leaves the status alone")
    func sheetTurnLocksRunRetryAndDone() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .failed)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let question = Question(
            header: "Commit",
            question: "Commit the fix now?",
            options: [Question.Option(label: "Commit", description: "One commit for the fix")]
        )
        let captured = LockIsolated<SendRequest?>(nil)
        let delivered = LockIsolated<Answer?>(nil)
        let closed = LockIsolated<[Session.ID]>([])
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([question])
                delivered.setValue(answer)
                return request.session
            }
            $0.agentClient.start = { @Sendable _ in
                Issue.record("A sheet Turn must not start a Session, nor Run start a run")
                throw CancellationError()
            }
            $0.agentClient.closeSession = { @Sendable id in closed.withValue { $0.append(id) } }
        }

        model.openSession(for: Self.issue(1, workflowID: workflowID))
        let engine = try #require(model.openSession?.engine)
        #expect(model.canRun)

        engine.draftText = "you forgot to commit"
        engine.submit()
        try await Self.eventually { engine.pendingQuestion != nil }

        let request = try #require(captured.value)
        #expect(request.session.id == Session.ID(rawValue: UUID(10)))
        #expect(request.session.mode == .write)
        #expect(request.session.addDirs == [Self.workflowDirectory])
        #expect(request.skill?.name == "implement-issue")
        #expect(request.inputs == nil)
        #expect(request.switchedOnTool == nil)
        #expect(request.onQuestion != nil)

        #expect(model.isBusy)
        #expect(model.hasWorkInFlight)
        #expect(!model.canRun)
        model.retry(1)
        model.start()
        #expect(!model.isRunning)
        model.closeSession()
        #expect(model.openSession != nil)
        #expect(closed.value.isEmpty)
        #expect(Self.status(database, workflowID: workflowID, number: 1) == .failed)

        let card = try #require(engine.pendingQuestion)
        card.toggle("Commit", at: 0)
        card.submit()
        await engine.runTask?.value

        #expect(delivered.value == .answered([QuestionAnswer(header: "Commit", selected: ["Commit"])]))
        #expect(!model.isBusy)
        #expect(!model.hasWorkInFlight)
        #expect(model.canRun)
        #expect(Self.status(database, workflowID: workflowID, number: 1) == .failed)

        model.closeSession()
        #expect(model.openSession == nil)
        try await Self.eventually { closed.value == [Session.ID(rawValue: UUID(10))] }
    }

    /// The Workflow's stop-all reaches a sheet Turn through the Phase's `cancel()`: the waiting question
    /// is declined, and the Turn cancelled once the grace has passed. The Phase reports the Turn in
    /// flight until it has wholly come down.
    @Test("Stopping the Phase declines a sheet Turn's question, then cancels the Turn")
    func stopDeclinesThenCancelsSheetTurn() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .done)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let delivered = LockIsolated<Answer?>(nil)
        let clock = TestClock()
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.continuousClock = clock
            $0.agentClient.send = { @Sendable request in
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([Question(header: "Go", question: "Go on?")])
                delivered.setValue(answer)
                // The agent carries on until `session/cancel` tears the Turn down.
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        }

        model.openSession(for: Self.issue(1, workflowID: workflowID))
        let engine = try #require(model.openSession?.engine)
        engine.draftText = "tweak the copy"
        engine.submit()
        try await Self.eventually { engine.pendingQuestion != nil }

        model.cancel()
        try await Self.eventually { delivered.value == .cancelled }
        #expect(!model.isBusy)
        #expect(model.hasWorkInFlight)

        await clock.advance(by: ChatEngine.declinedQuestionGrace)
        await engine.stopTask?.value
        await engine.runTask?.value

        #expect(!model.hasWorkInFlight)
        #expect(model.canRun)
        #expect(Self.status(database, workflowID: workflowID, number: 1) == .done)
    }

    // MARK: - Status after a sheet Turn

    /// The "agent forgot to commit" case: the user tells it to commit in the sheet, and the Issue flips on
    /// its own once the Turn ends. The halt banner clears and the Issue waiting on it reads as ready; with
    /// that Issue still `new`, the Phase does not complete.
    @Test("A failed Issue becomes done, its reason cleared, when HEAD moved past its baseline in a sheet Turn")
    func sheetTurnCommitFlipsFailedToDone() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(
                db, workflowID: workflowID, number: 1, status: .failed,
                failureReason: "The agent changed files but committed nothing", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
            try Self.seedIssue(db, workflowID: workflowID, number: 2, status: .new, dependencies: [1])
        }
        let head = LockIsolated("base")
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.worktreeClient.headSHA = { @Sendable _ in head.value }
            $0.agentClient.send = { @Sendable request in
                // The status is left alone while the Turn runs; only its end settles it.
                #expect(Self.status(database, workflowID: workflowID, number: 1) == .failed)
                head.setValue("committed")
                return request.session
            }
        }
        await model.refresh()
        #expect(model.haltingFailure?.number == 1)
        #expect(model.nodesByNumber[2]?.status == .pending)

        try await Self.sendSheetTurn(model, issue: 1, workflowID: workflowID)

        let row = try #require(Self.row(database, workflowID: workflowID, number: 1))
        #expect(row.statusValue == .done)
        #expect(row.failureReason == nil)
        try await Self.eventually { model.haltingFailure == nil }
        #expect(model.nodesByNumber[2]?.status == .ready)
        #expect(!Self.executeCompleted(database, workflowID: workflowID))
    }

    @Test("A failed Issue stays failed, its reason intact, when HEAD did not move in a sheet Turn")
    func sheetTurnWithoutCommitLeavesFailed() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(
                db, workflowID: workflowID, number: 1, status: .failed,
                failureReason: "I'm blocked on permissions", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.worktreeClient.headSHA = { @Sendable _ in "base" }
            $0.agentClient.send = { @Sendable request in request.session }
        }

        try await Self.sendSheetTurn(model, issue: 1, workflowID: workflowID)

        let row = try #require(Self.row(database, workflowID: workflowID, number: 1))
        #expect(row.statusValue == .failed)
        #expect(row.failureReason == "I'm blocked on permissions")
        #expect(row.baselineSHA == "base")
        #expect(!Self.executeCompleted(database, workflowID: workflowID))
    }

    @Test("A failed Issue stays failed when HEAD can't be read after a sheet Turn")
    func sheetTurnWithUnreadableHeadLeavesFailed() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(
                db, workflowID: workflowID, number: 1, status: .failed,
                failureReason: "No commit", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        struct HeadUnreadable: Error {}
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.worktreeClient.headSHA = { @Sendable _ in throw HeadUnreadable() }
            $0.agentClient.send = { @Sendable request in request.session }
        }

        try await Self.sendSheetTurn(model, issue: 1, workflowID: workflowID)

        let row = try #require(Self.row(database, workflowID: workflowID, number: 1))
        #expect(row.statusValue == .failed)
        #expect(row.failureReason == "No commit")
    }

    /// A finished Issue tweaked in the sheet stays `done` whatever the agent did — it has no baseline left
    /// to measure against, and a Turn that commits nothing doesn't undo its earlier work.
    @Test("A done Issue stays done after a sheet Turn")
    func sheetTurnLeavesDoneDone() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .done)
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.worktreeClient.headSHA = { @Sendable _ in "unchanged" }
            $0.agentClient.send = { @Sendable _ in throw CancellationError() }
        }

        try await Self.sendSheetTurn(model, issue: 1, workflowID: workflowID)

        #expect(Self.status(database, workflowID: workflowID, number: 1) == .done)
    }

    /// Fixing the last failure in the sheet completes the Phase there, unlocking Validate without a Run.
    @Test("The Execute Phase completes when a sheet Turn's flip leaves every Issue done")
    func sheetTurnFlipCompletesPhaseWhenAllDone() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(db, workflowID: workflowID, number: 1, status: .done)
            try Self.seedIssue(
                db, workflowID: workflowID, number: 2, status: .failed, dependencies: [1],
                failureReason: "No commit", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 2, id: UUID(20))
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.uuid = .incrementing
            $0.worktreeClient.headSHA = { @Sendable _ in "committed" }
            $0.agentClient.send = { @Sendable request in request.session }
        }
        #expect(!Self.executeCompleted(database, workflowID: workflowID))

        try await Self.sendSheetTurn(model, issue: 2, workflowID: workflowID)

        #expect(Self.status(database, workflowID: workflowID, number: 2) == .done)
        #expect(Self.executeCompleted(database, workflowID: workflowID))
    }

    /// The flip is per Issue: another Issue still `failed` keeps the Phase open.
    @Test("The Execute Phase does not complete while another Issue is not done")
    func sheetTurnFlipLeavesPhaseOpenWhileAnotherFails() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(
                db, workflowID: workflowID, number: 1, status: .failed,
                failureReason: "No commit", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
            try Self.seedIssue(
                db, workflowID: workflowID, number: 2, status: .failed,
                failureReason: "Blocked", baselineSHA: "base"
            )
        }
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.uuid = .incrementing
            $0.worktreeClient.headSHA = { @Sendable _ in "committed" }
            $0.agentClient.send = { @Sendable request in request.session }
        }

        try await Self.sendSheetTurn(model, issue: 1, workflowID: workflowID)

        #expect(Self.status(database, workflowID: workflowID, number: 1) == .done)
        #expect(Self.status(database, workflowID: workflowID, number: 2) == .failed)
        #expect(!Self.executeCompleted(database, workflowID: workflowID))
    }

    @Test("The check runs after a sheet Turn that threw")
    func sheetTurnThrownStillSettles() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(
                db, workflowID: workflowID, number: 1, status: .failed,
                failureReason: "No commit", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        struct HarnessCrashed: Error {}
        let head = LockIsolated("base")
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.uuid = .incrementing
            $0.worktreeClient.headSHA = { @Sendable _ in head.value }
            $0.agentClient.send = { @Sendable _ in
                // The commit landed before the Harness went down.
                head.setValue("committed")
                throw HarnessCrashed()
            }
        }

        try await Self.sendSheetTurn(model, issue: 1, workflowID: workflowID)

        #expect(model.openSession?.engine.errorText != nil)
        #expect(Self.status(database, workflowID: workflowID, number: 1) == .done)
        #expect(Self.executeCompleted(database, workflowID: workflowID))
    }

    @Test("The check runs after a stopped sheet Turn")
    func sheetTurnStoppedStillSettles() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try await database.write { db in
            try Self.seedIssue(
                db, workflowID: workflowID, number: 1, status: .failed,
                failureReason: "No commit", baselineSHA: "base"
            )
            try Self.seedSession(db, workflowID: workflowID, issueNumber: 1, id: UUID(10))
        }
        let head = LockIsolated("base")
        let committed = LockIsolated(false)
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.uuid = .incrementing
            $0.worktreeClient.headSHA = { @Sendable _ in head.value }
            $0.agentClient.send = { @Sendable request in
                // The agent commits, then carries on until the stop tears the Turn down.
                head.setValue("committed")
                committed.setValue(true)
                try await Task.sleep(for: .seconds(60))
                return request.session
            }
        }

        model.openSession(for: Self.issue(1, workflowID: workflowID))
        let engine = try #require(model.openSession?.engine)
        engine.draftText = "commit what you have"
        engine.submit()
        try await Self.eventually { committed.value }
        #expect(Self.status(database, workflowID: workflowID, number: 1) == .failed)

        model.cancel()
        await engine.runTask?.value

        #expect(Self.status(database, workflowID: workflowID, number: 1) == .done)
        #expect(Self.executeCompleted(database, workflowID: workflowID))
    }

    /// Opens `issue`'s Session in the sheet, sends one Turn and waits for it to have wholly ended.
    private static func sendSheetTurn(_ model: ExecuteModel, issue number: Int, workflowID: UUID) async throws {
        model.openSession(for: issue(number, workflowID: workflowID))
        let engine = try #require(model.openSession?.engine)
        engine.draftText = "commit your work"
        engine.submit()
        await engine.runTask?.value
        #expect(!engine.hasTurnInFlight)
    }

    private nonisolated static func row(_ database: any DatabaseWriter, workflowID: UUID, number: Int) -> IssueRow? {
        try? database.read { db in
            try IssueRow
                .where { $0.workflowID.eq(workflowID) && $0.number.eq(number) }
                .fetchOne(db)
        }
    }

    private nonisolated static func executeCompleted(_ database: any DatabaseWriter, workflowID: UUID) -> Bool {
        (try? database.read { db in
            try PhaseRow
                .where { $0.workflowID.eq(workflowID) && $0.kind.eq(PhaseKind.execute.rawValue) }
                .where { $0.status.eq(PhaseRow.completeStatus) }
                .where { !$0.isDeleted }
                .fetchOne(db)
        }) != nil
    }

    private static let workflowDirectory = URL(fileURLWithPath: "/workflows/open-session", isDirectory: true)

    private static func openSessionModel(
        database: any DatabaseWriter,
        workflowID: UUID,
        _ configure: (inout DependencyValues) -> Void = { _ in }
    ) -> ExecuteModel {
        withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            configure(&$0)
        } operation: {
            ExecuteModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: workflowDirectory
            ))
        }
    }

    /// An Issue row as the inspector hands it over — the model reads only its number and title.
    private static func issue(_ number: Int, workflowID: UUID) -> IssueRow {
        IssueRow(
            id: UUID(), workflowID: workflowID, number: number, title: "Issue \(number)",
            createdAt: fixedDate, updatedAt: fixedDate
        )
    }

    private nonisolated static func seedIssue(
        _ db: Database, workflowID: UUID, number: Int, status: IssueRow.Status,
        dependencies: [Int] = [], failureReason: String? = nil, baselineSHA: String? = nil
    ) throws {
        try WorkflowRow
            .upsert { WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate) }
            .execute(db)
        try IssueRow.insert {
            IssueRow(
                id: UUID(), workflowID: workflowID, number: number, title: "Issue \(number)",
                body: "Implement \(number).", dependencies: dependencies, status: status.rawValue,
                failureReason: failureReason, baselineSHA: baselineSHA, createdAt: fixedDate, updatedAt: fixedDate
            )
        }
        .execute(db)
    }

    private nonisolated static func seedSession(
        _ db: Database, workflowID: UUID, issueNumber: Int, id: UUID, createdAt: Date = fixedDate
    ) throws {
        try SessionRow.insert {
            SessionRow(
                id: id, workflowID: workflowID, worktreePath: "/worktree",
                mode: AgentMode.write.rawValue, kind: SessionKind.execute.rawValue, issueNumber: issueNumber,
                createdAt: createdAt, updatedAt: createdAt
            )
        }
        .execute(db)
    }

    private nonisolated static func status(_ database: any DatabaseWriter, workflowID: UUID, number: Int) -> IssueRow.Status? {
        try? database.read { db in
            try IssueRow
                .where { $0.workflowID.eq(workflowID) && $0.number.eq(number) }
                .fetchOne(db)
        }?.statusValue
    }

    private static func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Condition never held")
    }

    /// Seeds an `execute` Session for `issueNumber` and one Turn carrying `finalAnswer`, the shape
    /// `lastTurnAnswer(for:)` reads back through `session(forIssue:)` + `latestTurnFinalAnswer`.
    private static func seedRun(
        _ db: Database, workflowID: UUID, issueNumber: Int, finalAnswer: String?
    ) throws {
        let sessionID = UUID()
        try SessionRow.insert {
            SessionRow(
                id: sessionID, workflowID: workflowID, worktreePath: "/worktree",
                mode: "write", kind: SessionKind.execute.rawValue, issueNumber: issueNumber,
                createdAt: fixedDate, updatedAt: fixedDate
            )
        }
        .execute(db)
        try TurnRow.insert {
            TurnRow(
                id: UUID(), sessionID: sessionID, finalAnswer: finalAnswer,
                createdAt: fixedDate, updatedAt: fixedDate
            )
        }
        .execute(db)
    }

    private static func seed(_ database: any DatabaseWriter, workflowID: UUID) throws {
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
            let issues: [IssueRow] = [
                IssueRow(id: UUID(), workflowID: workflowID, number: 1, title: "Root",
                         dependencies: [], createdAt: fixedDate, updatedAt: fixedDate),
                IssueRow(id: UUID(), workflowID: workflowID, number: 2, title: "Middle",
                         dependencies: [1], createdAt: fixedDate, updatedAt: fixedDate),
                IssueRow(id: UUID(), workflowID: workflowID, number: 3, title: "Leaf",
                         dependencies: [2], createdAt: fixedDate, updatedAt: fixedDate),
            ]
            for issue in issues {
                try IssueRow.insert { issue }.execute(db)
            }
        }
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ExecuteTests-\(UUID().uuidString)", isDirectory: true)
        return try openWorkflowDatabase(at: dir)
    }
}
