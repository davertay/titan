import Agent
import Clocks
import Dependencies
import Foundation
import IssueMCP
import PullRequests
import Skills
import SQLiteData
import Store
import Testing
import Worktree

@testable import Chat
@testable import Validate

private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

@MainActor
@Suite("ValidateModel")
struct ValidateModelTests {

    @Test("review-code-quality Skill resolves from the bundle")
    func reviewSkillResolves() {
        let resource = ReviewPersona.codeQuality.skillResource
        #expect(resource.name == "review-code-quality")
        #expect(FileManager.default.fileExists(atPath: resource.fileUrl.path))
    }

    @Test("Runs a Persona as a read-only validate Session and keeps the Summary it submits")
    func capturesSubmittedSummaryAndMarksReviewed() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let resource = ReviewPersona.codeQuality.skillResource
        let captured = LockIsolated<StartRequest?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.uuid = .incrementing
            $0.agentClient.start = { @Sendable request in
                captured.setValue(request)
                // The final answer differs from the submitted Summary: only the submission counts.
                return try await Self.startSession(
                    for: request, id: UUID(100), submitting: "The code reads cleanly.", finalAnswer: "Done."
                )
            }
            // A review must never construct a chat engine, so resume must never be reached.
            $0.agentClient.send = { @Sendable _ in
                Issue.record("ValidateModel.review must not resume a Session")
                throw CancellationError()
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await Self.runScoped(model, .codeQuality)

        let request = try #require(captured.value)
        #expect(request.mode == .readOnly)
        #expect(request.worktree == FileManager.default.temporaryDirectory)
        #expect(request.workflowID == workflowID)
        #expect(request.kind == .validate)
        #expect(request.issueNumber == nil)
        #expect(request.skill == resource)
        // The review switches no tool on: `propose_issue` is served to a `.validate` Session for its
        // whole life, attached by the Agent at `session/new` (ADR 0012).
        #expect(request.switchedOnTool == nil)
        // Nobody watches a review, so it offers no answer and `ask_user` stays off: a question can't
        // wedge it.
        #expect(request.onQuestion == nil)

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "reviewed")
        #expect(row.summary == "The code reads cleanly.")
        #expect(row.failureReason == nil)
        // Linked before the run to the id the model generated and passed in, not the stub's fallback.
        #expect(row.sessionID == request.sessionID)
    }

    @Test("Forward-links the Session before the run starts, so activity maps to the Persona live")
    func linksSessionBeforeRunStarts() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let linkedDuringRun = LockIsolated<UUID?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.uuid = .incrementing
            $0.agentClient.start = { @Sendable request in
                // The forward-link must already exist while the Turn is streaming — that's what lets the
                // live `@Fetch` attribute the streamed blocks to this Persona's card.
                let row = try await database.read { db in
                    try ReviewRow
                        .where { $0.workflowID.eq(workflowID) && $0.kind.eq("code-quality") }
                        .fetchOne(db)
                }
                linkedDuringRun.setValue(row?.sessionID)
                return try await Self.startSession(
                    for: request, id: UUID(100), submitting: "The code reads cleanly."
                )
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await Self.runScoped(model, .codeQuality)

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(linkedDuringRun.value == row.sessionID)
        #expect(row.sessionID != nil)
    }

    @Test("A Turn that ends without calling submit_review leaves the Review failed, whatever its final message")
    func failsWithoutSubmitReview() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.uuid = .incrementing
            $0.agentClient.start = { @Sendable request in
                // Findings-shaped prose in the final message must not be taken for a Summary.
                try await Self.startSession(
                    for: request, id: UUID(100), submitting: nil, finalAnswer: "The code reads cleanly."
                )
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await Self.runScoped(model, .codeQuality)

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "failed")
        #expect(row.summary == nil)
        #expect(row.failureReason == ValidateModel.noSummaryReason)
    }

    @Test("A re-run that submits nothing fails rather than keeping the previous run's Summary")
    func reRunWithoutSubmitReviewDropsTheOldSummary() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReview(
            database, workflowID: workflowID, kind: "code-quality", status: "reviewed", summary: "Old findings."
        )

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.uuid = .incrementing
            $0.agentClient.start = { @Sendable request in
                try await Self.startSession(for: request, id: UUID(100), submitting: nil, finalAnswer: "")
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await Self.runScoped(model, .codeQuality)

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "failed")
        #expect(row.summary == nil)
    }

    @Test("Records failed with the reason when the review Turn throws")
    func marksFailedOnThrow() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.uuid = .incrementing
            $0.agentClient.start = { @Sendable _ in throw AgentError.cancelled }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await Self.runScoped(model, .codeQuality)

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "failed")
        #expect(row.summary == nil)
        #expect(row.failureReason == AgentError.cancelled.localizedDescription)
    }

    @Test("Cancelling a live run leaves the review failed with an Interrupted reason")
    func cancelAllInterruptsLiveRun() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let started = LockIsolated(false)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.uuid = .incrementing
            $0.agentClient.start = { @Sendable _ in
                started.setValue(true)
                // Hang until cancelled, so cancelAll has a live Turn to interrupt.
                try await Task.sleep(for: .seconds(60))
                return try await Self.startSession(for: nil, id: UUID(100), submitting: nil)
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        // Create the run task inside a uuid scope so its Store writes resolve `\.uuid` (production uses
        // the globally-prepared live generator; tests forbid that fallback).
        let task: Task<Void, Never>? = await withDependencies {
            $0.uuid = .incrementing
        } operation: {
            model.run(.codeQuality)
            // Wait until the run has reached the (hanging) Turn before cancelling.
            while !started.value { await Task.yield() }
            return model.runTasks.withValue { $0[.codeQuality] }
        }
        model.cancelAll()
        await task?.value

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "failed")
        #expect(row.failureReason?.contains("Interrupted") == true)
    }

    @Test("Code Quality and Security run concurrently, each producing its own Summary")
    func concurrentPersonasProduceSeparateSummaries() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let nextSessionID = LockIsolated(100)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                // Distinguish the two Personas by their Skill so each gets its own Summary.
                let isSecurity = request.skill?.name == "review-security"
                let summary = isSecurity ? "No security issues found." : "The code reads cleanly."
                let id = nextSessionID.withValue { value -> Int in value += 1; return value }
                return try await Self.startSession(for: request, id: UUID(id), submitting: summary)
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        // Start both at once; both tasks share the run map, neither blocks the other.
        await withDependencies {
            $0.uuid = .incrementing
        } operation: {
            model.run(.codeQuality)
            model.run(.security)
            let tasks = model.runTasks.withValue { Array($0.values) }
            for task in tasks { await task.value }
        }

        let codeQuality = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        let security = try #require(try Self.review(database, workflowID: workflowID, kind: "security"))
        #expect(codeQuality.status == "reviewed")
        #expect(security.status == "reviewed")
        #expect(codeQuality.summary == "The code reads cleanly.")
        #expect(security.summary == "No security issues found.")
        // Distinct rows, distinct linked Sessions.
        #expect(codeQuality.id != security.id)
        #expect(codeQuality.sessionID != security.sessionID)
    }

    @Test("Stale running rows are reconciled to failed on first refresh (window open)")
    func reconcilesStaleRunningOnOpen() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReview(database, workflowID: workflowID, kind: "code-quality", status: "running")

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.refresh()

        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "failed")
        #expect(row.failureReason?.isEmpty == false)
    }

    // MARK: - Open Session

    @Test("Open Session is absent for a Persona that never ran, and opens the latest review's Session with its transcript")
    func openSessionNeedsASessionAndShowsTheReview() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReviewedPersona(database, workflowID: workflowID, kind: "code-quality", sessionID: UUID(10))
        let model = Self.openSessionModel(database: database, workflowID: workflowID)
        await model.refresh()

        // Security never ran, so there is no Session to show the button for.
        #expect(model.reviewSession(for: .security) == nil)
        #expect(!model.canOpenSession(for: .security))
        model.openSession(for: .security)
        #expect(model.openSession == nil)

        #expect(model.canOpenSession(for: .codeQuality))
        model.openSession(for: .codeQuality)
        let open = try #require(model.openSession)
        #expect(open.id == Session.ID(rawValue: UUID(10)))
        #expect(open.engine.session?.id == Session.ID(rawValue: UUID(10)))
        #expect(open.title == "\(ReviewPersona.codeQuality.title) review")
        // The review run's transcript shows above the composer.
        try await Self.eventually {
            open.engine.turns.first?.prompt == ValidateModel.reviewPrompt
        }
    }

    @Test("Open Session is disabled while the Persona reviews or a Turn holds its Session, not while another Persona reviews")
    func openSessionGating() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReviewedPersona(database, workflowID: workflowID, kind: "code-quality", sessionID: UUID(10))
        let subscriber = LockIsolated<AsyncStream<Set<Session.ID>>.Continuation?>(nil)
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.agentClient.busySessions = {
                let (stream, continuation) = AsyncStream<Set<Session.ID>>.makeStream()
                subscriber.setValue(continuation)
                return stream
            }
            // Every review hangs until cancelled.
            $0.agentClient.start = { @Sendable _ in
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
        }
        await model.refresh()
        try await Self.eventually { subscriber.value != nil }

        withDependencies { $0.uuid = .incrementing } operation: { model.run(.security) }
        #expect(model.isRunning(.security))
        #expect(model.canOpenSession(for: .codeQuality))

        subscriber.value?.yield([Session.ID(rawValue: UUID(10))])
        try await Self.eventually { !model.canOpenSession(for: .codeQuality) }
        model.openSession(for: .codeQuality)
        #expect(model.openSession == nil)

        subscriber.value?.yield([])
        try await Self.eventually { model.canOpenSession(for: .codeQuality) }

        withDependencies { $0.uuid = .incrementing } operation: { model.run(.codeQuality) }
        #expect(!model.canOpenSession(for: .codeQuality))
        model.openSession(for: .codeQuality)
        #expect(model.openSession == nil)

        model.cancelAll()
        for task in model.runTasks.withValue({ Array($0.values) }) { await task.value }
        subscriber.value?.finish()
    }

    /// The sheet's Turn resumes the Persona's Session attended, read-only and under its Skill, and puts its
    /// question on the card. `submit_review` is refused, so the review row is untouched whatever the
    /// Persona's status; `propose_issue` still lands a Proposed Issue. While the Turn runs, the Phase
    /// reports it as running and the sheet can't be dismissed.
    @Test(
        "A sheet Turn leaves the review row alone, even through submit_review, and can propose an Issue",
        arguments: [ReviewStatus.reviewed, .failed]
    )
    func sheetTurnLeavesReviewRowAlone(status: ReviewStatus) async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReviewedPersona(
            database, workflowID: workflowID, kind: "code-quality", sessionID: UUID(10), status: status.rawValue,
            summary: status == .reviewed ? "The code reads cleanly." : nil
        )
        let before = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        let question = Question(
            header: "Fix",
            question: "Propose a fix for the naming?",
            options: [Question.Option(label: "Propose", description: "One Proposed Issue")]
        )
        let captured = LockIsolated<SendRequest?>(nil)
        let submitted = LockIsolated<Bool?>(nil)
        let delivered = LockIsolated<Answer?>(nil)
        let closed = LockIsolated<[Session.ID]>([])
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                // What the Session's Hercules tools server does with the agent's calls.
                let accepted = try request.database.submitReviewSummary(
                    workflowID: workflowID, sessionID: UUID(10), summary: "A different Summary.", now: fixedDate
                )
                submitted.setValue(accepted)
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([question])
                delivered.setValue(answer)
                try withDependencies { $0.uuid = .incrementing } operation: {
                    try proposeIssue(
                        ProposeIssueArguments(title: "Rename the helpers", body: "They read as verbs."),
                        workflowID: workflowID, into: request.database
                    )
                }
                return request.session
            }
            $0.agentClient.start = { @Sendable _ in
                Issue.record("A sheet Turn must not start a Session")
                throw CancellationError()
            }
            $0.agentClient.closeSession = { @Sendable id in closed.withValue { $0.append(id) } }
        }
        await model.refresh()

        model.openSession(for: .codeQuality)
        let engine = try #require(model.openSession?.engine)
        #expect(!model.isBusy)
        #expect(!model.hasWorkInFlight)

        engine.draftText = "propose a fix for that"
        engine.submit()
        try await Self.eventually { engine.pendingQuestion != nil }

        let request = try #require(captured.value)
        #expect(request.session.id == Session.ID(rawValue: UUID(10)))
        #expect(request.session.mode == .readOnly)
        // A `.validate` Session is what has `propose_issue` and `submit_review` served.
        #expect(request.session.kind == .validate)
        #expect(request.skill == ReviewPersona.codeQuality.skillResource)
        #expect(request.switchedOnTool == nil)
        #expect(request.onQuestion != nil)
        #expect(submitted.value == false)

        #expect(model.isBusy)
        #expect(model.hasWorkInFlight)
        model.closeSession()
        #expect(model.openSession != nil)
        #expect(closed.value.isEmpty)

        let card = try #require(engine.pendingQuestion)
        card.toggle("Propose", at: 0)
        card.submit()
        await engine.runTask?.value

        #expect(delivered.value == .answered([QuestionAnswer(header: "Fix", selected: ["Propose"])]))
        #expect(!model.isBusy)
        #expect(!model.hasWorkInFlight)
        let after = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(after.status == before.status)
        #expect(after.summary == before.summary)
        #expect(after.failureReason == before.failureReason)
        #expect(after.sessionID == before.sessionID)
        #expect(after.updatedAt == before.updatedAt)
        let proposed = try await database.read { db in
            try IssueRow.where { $0.workflowID.eq(workflowID) }.fetchAll(db)
        }
        #expect(proposed.map(\.title) == ["Rename the helpers"])
        #expect(proposed.map(\.statusValue) == [.proposed])

        model.closeSession()
        #expect(model.openSession == nil)
        try await Self.eventually { closed.value == [Session.ID(rawValue: UUID(10))] }
    }

    /// The Workflow's stop-all reaches a sheet Turn through `cancelAll()`: the waiting question is
    /// declined, and the Turn cancelled once the grace has passed. The Phase reports the Turn in flight
    /// until it has wholly come down.
    @Test("cancelAll declines a sheet Turn's question, then cancels the Turn")
    func cancelAllStopsSheetTurn() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReviewedPersona(database, workflowID: workflowID, kind: "code-quality", sessionID: UUID(10))
        let before = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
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
        await model.refresh()

        model.openSession(for: .codeQuality)
        let engine = try #require(model.openSession?.engine)
        engine.draftText = "look again at the naming"
        engine.submit()
        try await Self.eventually { engine.pendingQuestion != nil }
        #expect(model.isBusy)
        #expect(model.hasWorkInFlight)

        model.cancelAll()
        try await Self.eventually { delivered.value == .cancelled }
        #expect(!model.isBusy)
        #expect(model.hasWorkInFlight)

        await clock.advance(by: ChatEngine.declinedQuestionGrace)
        await engine.stopTask?.value
        await engine.runTask?.value

        #expect(!model.hasWorkInFlight)
        let after = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(after.status == before.status)
        #expect(after.summary == before.summary)
    }

    @Test("Re-run after a sheet Turn starts a fresh Session and hands back a fresh Summary")
    func rerunAfterSheetTurn() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedReviewedPersona(database, workflowID: workflowID, kind: "code-quality", sessionID: UUID(10))
        let started = LockIsolated<StartRequest?>(nil)
        let model = Self.openSessionModel(database: database, workflowID: workflowID) {
            $0.agentClient.send = { @Sendable request in request.session }
            $0.agentClient.closeSession = { @Sendable _ in }
            $0.agentClient.start = { @Sendable request in
                started.setValue(request)
                return try await Self.startSession(for: request, id: UUID(100), submitting: "A fresh Summary.")
            }
        }
        await model.refresh()

        model.openSession(for: .codeQuality)
        let engine = try #require(model.openSession?.engine)
        engine.draftText = "anything else?"
        engine.submit()
        await engine.runTask?.value
        model.closeSession()

        await Self.runScoped(model, .codeQuality)

        let request = try #require(started.value)
        let row = try #require(try Self.review(database, workflowID: workflowID, kind: "code-quality"))
        #expect(row.status == "reviewed")
        #expect(row.summary == "A fresh Summary.")
        #expect(row.sessionID == request.sessionID)
        #expect(row.sessionID != UUID(10))
    }

    // MARK: - Open Pull Request

    @Test("PR opens only when every non-deleted Issue is done")
    func prGateRequiresAllIssuesDone() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedIssue(database, workflowID: workflowID, number: 1, status: "done")
        try Self.seedIssue(database, workflowID: workflowID, number: 2, status: "proposed")

        let model = Self.makeModel(database: database, workflowID: workflowID)
        await model.refresh()
        // A proposed Issue is outstanding.
        #expect(model.canOpenPullRequest == false)

        // Deny-equivalent: remove the proposed Issue, leaving only the done one.
        try await database.write { db in
            try IssueRow
                .where { $0.workflowID.eq(workflowID) && $0.number.eq(2) }
                .update { $0.isDeleted = true }
                .execute(db)
        }
        await model.refresh()
        #expect(model.canOpenPullRequest == true)
    }

    @Test("Empty Workflow can't open a PR")
    func prGateRejectsEmpty() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = Self.makeModel(database: database, workflowID: workflowID)
        await model.refresh()
        #expect(model.canOpenPullRequest == false)
    }

    @Test("Open Pull Request rebases onto base before pushing, returns the compare URL, and confirms")
    func openPullRequestRebasesThenPushesAndReturnsURL() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let pushed = LockIsolated<URL?>(nil)
        // Records the git steps in call order so we can assert the rebase ran before the push.
        let order = LockIsolated<[String]>([])
        let compareURL = URL(string: "https://github.com/acme/widgets/compare/main...feature?expand=1")!

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in order.withValue { $0.append("rebase") } }
            $0.worktreeClient.push = { @Sendable worktree in
                order.withValue { $0.append("push") }
                pushed.setValue(worktree)
            }
            $0.worktreeClient.compareURL = { @Sendable _ in compareURL }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: URL(fileURLWithPath: "/tmp/worktree"),
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        let url = await model.openPullRequest()

        #expect(url == compareURL)
        #expect(order.value == ["rebase", "push"])
        #expect(pushed.value == URL(fileURLWithPath: "/tmp/worktree"))
        #expect(model.pullRequestConfirmation == "Branch pushed — finish on GitHub")
        #expect(model.pullRequestError == nil)
        #expect(model.isOpeningPullRequest == false)
    }

    @Test("A rebase conflict aborts before pushing: no URL, no push, friendly error")
    func openPullRequestConflictDoesNotPush() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let pushed = LockIsolated(false)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in
                throw WorktreeError.rebaseConflict(base: "main")
            }
            $0.worktreeClient.push = { @Sendable _ in pushed.setValue(true) }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(pushed.value == false)
        #expect(model.pullRequestConfirmation == nil)
        #expect(model.pullRequestError?.contains("conflicts with `main`") == true)
        #expect(model.isOpeningPullRequest == false)
    }

    @Test("A second concurrent Open Pull Request no-ops; git steps don't double")
    func openPullRequestIsReentrancySafe() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let rebaseCount = LockIsolated(0)
        let pushCount = LockIsolated(0)
        let compareURL = URL(string: "https://github.com/acme/widgets/compare/main...feature?expand=1")!
        // Holds the first call inside its detached rebase so the second call lands while it's in flight.
        let gate = DispatchSemaphore(value: 0)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in
                rebaseCount.withValue { $0 += 1 }
                gate.wait()
            }
            $0.worktreeClient.push = { @Sendable _ in pushCount.withValue { $0 += 1 } }
            $0.worktreeClient.compareURL = { @Sendable _ in compareURL }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        // First call runs until it suspends inside the (gated) detached rebase, flag now set.
        let first = Task { await model.openPullRequest() }
        while rebaseCount.value < 1 { await Task.yield() }

        // Second call sees the in-flight flag and no-ops without touching git.
        let second = await model.openPullRequest()
        #expect(second == nil)

        gate.signal()
        let firstURL = await first.value

        #expect(firstURL == compareURL)
        #expect(rebaseCount.value == 1)
        #expect(pushCount.value == 1)
        #expect(model.isOpeningPullRequest == false)
    }

    @Test("A failed push surfaces an error and no URL")
    func openPullRequestSurfacesPushError() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.push = { @Sendable _ in throw WorktreeError.unsupportedRemote("nope") }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(model.pullRequestError != nil)
        #expect(model.pullRequestConfirmation == nil)
    }

    // MARK: - Renaming the branch at the first push

    @Test("The first push renames the original branch to hercules/<slug> before rebasing and pushing")
    func firstPushRenamesToTheSlug() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID, title: "Export reports", slug: "csv-export")
        let git = GitSteps()

        let model = Self.makeModel(database: database, workflowID: workflowID, git: git)
        _ = await model.openPullRequest()

        #expect(git.checked.value == ["hercules/csv-export"])
        #expect(git.steps.value == ["rename hercules/csv-export", "rebase", "push"])
        #expect(model.pullRequestError == nil)
    }

    @Test("Without a slug, the branch is named after the slugified title")
    func firstPushDerivesTheSlugFromTheTitle() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID, title: "Export reports as CSV!")
        let git = GitSteps()

        let model = Self.makeModel(database: database, workflowID: workflowID, git: git)
        _ = await model.openPullRequest()

        #expect(git.steps.value == ["rename hercules/export-reports-as-csv", "rebase", "push"])
    }

    @Test("Without a slug or a title, the push stays on hercules/<short-id>")
    func firstPushWithoutANameDoesNotRename() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let git = GitSteps()

        let model = Self.makeModel(database: database, workflowID: workflowID, git: git)
        _ = await model.openPullRequest()

        #expect(git.checked.value.isEmpty)
        #expect(git.steps.value == ["rebase", "push"])
    }

    @Test("A branch the user switched or renamed by hand is left alone")
    func firstPushLeavesAHandRenamedBranchAlone() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID, slug: "csv-export")
        let git = GitSteps(currentBranch: "my-own-branch")

        let model = Self.makeModel(database: database, workflowID: workflowID, git: git)
        _ = await model.openPullRequest()

        #expect(git.checked.value.isEmpty)
        #expect(git.steps.value == ["rebase", "push"])
    }

    @Test(
        "A Workflow whose branch was already pushed is never renamed",
        arguments: [false, true]
    )
    func anAlreadyPushedBranchIsNotRenamed(storingAPullRequest: Bool) async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID, slug: "csv-export")
        if storingAPullRequest {
            try database.setPullRequest(
                workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
                now: fixedDate
            )
        } else {
            try database.setPushedCommit(workflowID: workflowID, sha: "abc", now: fixedDate)
        }
        let git = GitSteps()

        let model = Self.makeModel(database: database, workflowID: workflowID, git: git)
        _ = await model.openPullRequest()

        #expect(git.checked.value.isEmpty)
        #expect(git.steps.value == ["rebase", "push"])
    }

    @Test("An existing branch of the new name blocks the push without renaming anything")
    func anExistingBranchBlocksThePush() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID, slug: "csv-export")
        let git = GitSteps(existing: ["hercules/csv-export"])

        let model = Self.makeModel(database: database, workflowID: workflowID, git: git)
        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(git.steps.value.isEmpty)
        #expect(
            model.pullRequestError
                == "Branch hercules/csv-export already exists — change the slug in Workflow Settings."
        )
        #expect(model.pullRequestConfirmation == nil)
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pushedCommit == nil)
    }

    // MARK: - Creating the pull request

    @Test("The repository check runs in the worktree and keeps its decision")
    func checksTheRepository() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let checked = LockIsolated<URL?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.pullRequestClient.checkRepository = { @Sendable worktree in
                checked.setValue(worktree)
                return .readOnly(permission: "READ")
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        #expect(model.repositoryCheck == nil)

        await model.checkRepository()

        #expect(checked.value == FileManager.default.temporaryDirectory)
        #expect(model.repositoryCheck == .readOnly(permission: "READ"))
    }

    @Test("A usable repository gets a pull request from the template, stored on the Workflow, with no URL to open")
    func createsThePullRequestWhenUsable() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedIssue(database, workflowID: workflowID, number: 1, status: "done")
        try Self.seedReview(
            database, workflowID: workflowID, kind: "security", status: "reviewed", summary: "No findings."
        )
        let workflowDirectory = try Self.makeWorkflowDirectory(prd: "# Export reports\n\nCSV exports.\n")
        let order = LockIsolated<[String]>([])
        let created = LockIsolated<(URL, String, String)?>(nil)
        let pullRequestURL = URL(string: "https://github.com/acme/widgets/pull/42")!

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in order.withValue { $0.append("rebase") } }
            $0.worktreeClient.push = { @Sendable _ in order.withValue { $0.append("push") } }
            $0.worktreeClient.compareURL = { @Sendable _ in
                Issue.record("A usable repository never builds a compare URL")
                return URL(string: "https://github.com")!
            }
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.createPullRequest = { @Sendable worktree, title, body in
                order.withValue { $0.append("create") }
                created.setValue((worktree, title, body))
                return PullRequest(number: 42, url: pullRequestURL)
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: workflowDirectory
            ))
        }
        await model.refresh()
        await model.checkRepository()

        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(order.value == ["rebase", "push", "create"])
        let (worktree, title, body) = try #require(created.value)
        #expect(worktree == FileManager.default.temporaryDirectory)
        #expect(title == "Export reports")
        #expect(body == "CSV exports.\n\n## Issues\n\n- Issue 1\n\n## Reviews\n\n### Security\n\nNo findings.")
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequestNumber == 42)
        #expect(row.pullRequest == pullRequestURL)
        #expect(model.pullRequestConfirmation == "Pull request #42 opened")
        #expect(model.pullRequestError == nil)
    }

    @Test("Without a PRD the template reads the Design summary, and a nameless document takes the Workflow's name")
    func templateFallsBackToTheDesignSummary() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID, title: "CSV export")
        let workflowDirectory = try Self.makeWorkflowDirectory(prd: nil)
        let summary = workflowDirectory.appending(path: "phases/design/summary.md")
        try FileManager.default.createDirectory(
            at: summary.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try "## Goal\n\nLet users export reports.\n".write(to: summary, atomically: true, encoding: .utf8)
        try withDependencies { $0.uuid = .incrementing } operation: {
            try database.completePhase(
                workflowID: workflowID, kind: .design, artifactPath: summary.path, id: UUID(), now: fixedDate
            )
        }

        let model = Self.makeModel(database: database, workflowID: workflowID, workflowDirectory: workflowDirectory)
        await model.refresh()

        let template = try model.pullRequestTemplate()

        #expect(template.title == "CSV export")
        #expect(template.body == "Let users export reports.")
    }

    @Test("A repository that isn't usable keeps today's push-and-compare behaviour and stores nothing")
    func fallsBackToTheCompareURLWhenNotUsable() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let compareURL = URL(string: "https://github.com/acme/widgets/compare/main...feature?expand=1")!

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.compareURL = { @Sendable _ in compareURL }
            $0.pullRequestClient.checkRepository = { @Sendable _ in .noConnection(.unavailable(.notFound)) }
            $0.pullRequestClient.createPullRequest = { @Sendable _, _, _ in
                Issue.record("A repository that isn't usable never creates a pull request")
                throw CancellationError()
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.checkRepository()

        let url = await model.openPullRequest()

        #expect(url == compareURL)
        #expect(model.pullRequestConfirmation == "Branch pushed — finish on GitHub")
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequest == nil)
    }

    @Test("A failed create surfaces the forge's error and stores nothing")
    func surfacesACreateFailure() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let failure = CommandFailure(
            tool: URL(fileURLWithPath: "/opt/homebrew/bin/gh"), command: "gh pr create", message: "No commits between main and feature"
        )

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.createPullRequest = { @Sendable _, _, _ in throw PullRequestError.failed(failure) }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.checkRepository()

        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(model.pullRequestError == "`gh pr create` failed: No commits between main and feature")
        #expect(model.pullRequestConfirmation == nil)
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequest == nil)
    }

    @Test("Once a pull request is stored, the button only pushes")
    func onlyPushesOnceAPullRequestIsStored() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
            now: fixedDate
        )
        let pushed = LockIsolated(false)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.push = { @Sendable _ in pushed.setValue(true) }
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.createPullRequest = { @Sendable _, _, _ in
                Issue.record("A stored pull request is never created again")
                throw CancellationError()
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.checkRepository()

        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(pushed.value)
        #expect(model.pullRequestConfirmation == "Branch pushed — pull request updated")
    }

    // MARK: - Updating the pull request

    @Test("The button reads Open Pull Request until a pull request is stored, then Update pull request")
    func buttonTitleFollowsTheStoredPullRequest() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = Self.makeModel(database: database, workflowID: workflowID)
        await model.refresh()
        #expect(model.pullRequestButtonTitle == "Open Pull Request")

        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
            now: fixedDate
        )
        await model.refreshPushState()
        #expect(model.pullRequestButtonTitle == "Update pull request")
    }

    @Test("The button's help explains opening, then updating, and says what's happening while it pushes")
    func buttonHelpFollowsThePullRequestState() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = Self.makeModel(database: database, workflowID: workflowID)
        await model.refresh()
        #expect(
            model.pullRequestButtonHelp
                == "Push the branch and open a GitHub pull request — enabled once every Issue is done"
        )

        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
            now: fixedDate
        )
        await model.refreshPushState()
        #expect(
            model.pullRequestButtonHelp
                == "Rebase onto the base branch and push to the pull request — enabled once there's a new commit to push"
        )

        model.isOpeningPullRequest = true
        #expect(model.pullRequestButtonHelp == "Updating branch and pushing…")
    }

    @Test("Update pull request is disabled at the commit last pushed and enabled by a new one, without touching the network")
    func updateIsEnabledOnlyByANewCommit() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedIssue(database, workflowID: workflowID, number: 1, status: "done")
        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
            now: fixedDate
        )
        try database.setPushedCommit(workflowID: workflowID, sha: "abc", now: fixedDate)
        let head = LockIsolated("abc")

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.headSHA = { @Sendable _ in head.value }
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in
                Issue.record("Deciding whether there's anything to push never fetches")
            }
            $0.worktreeClient.push = { @Sendable _ in Issue.record("Deciding never pushes") }
            $0.pullRequestClient.checkRepository = { @Sendable _ in
                Issue.record("Deciding never asks the forge")
                return .usable
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.refresh()
        #expect(model.canOpenPullRequest == false)

        head.setValue("def")
        await model.refreshPushState()
        #expect(model.canOpenPullRequest == true)
    }

    @Test("A pull request adopted before the app ever pushed can be updated")
    func updateIsEnabledWithNothingRecorded() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedIssue(database, workflowID: workflowID, number: 1, status: "done")
        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
            now: fixedDate
        )

        let model = Self.makeModel(database: database, workflowID: workflowID)
        await model.refresh()

        #expect(model.canOpenPullRequest == true)
    }

    @Test("Update pull request rebases, pushes, records the remote-tracking commit, and is then disabled")
    func updateRecordsThePushedCommit() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        try Self.seedIssue(database, workflowID: workflowID, number: 1, status: "done")
        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!,
            now: fixedDate
        )
        try database.setPushedCommit(workflowID: workflowID, sha: "abc", now: fixedDate)
        let order = LockIsolated<[String]>([])

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.headSHA = { @Sendable _ in "def" }
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in order.withValue { $0.append("rebase") } }
            $0.worktreeClient.push = { @Sendable _ in order.withValue { $0.append("push") } }
            $0.worktreeClient.remoteTrackingSHA = { @Sendable _ in "def" }
            $0.worktreeClient.compareURL = { @Sendable _ in
                Issue.record("Updating never opens the browser")
                return URL(string: "https://github.com")!
            }
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.createPullRequest = { @Sendable _, _, _ in
                Issue.record("Updating never creates a pull request")
                throw CancellationError()
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.refresh()
        await model.checkRepository()
        #expect(model.canOpenPullRequest == true)

        let url = await model.openPullRequest()

        #expect(url == nil)
        #expect(order.value == ["rebase", "push"])
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pushedCommit == "def")
        #expect(row.pullRequestNumber == 42)
        #expect(model.canOpenPullRequest == false)
    }

    @Test("Opening the pull request records the commit it pushed")
    func openingRecordsThePushedCommit() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.remoteTrackingSHA = { @Sendable _ in "abc" }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        _ = await model.openPullRequest()

        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pushedCommit == "abc")
    }

    // MARK: - Falling back and adopting

    @Test("Not usable: a warning says why, and no pull request is looked for")
    func warnsAndLooksForNothingWhenNotUsable() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.pullRequestClient.checkRepository = { @Sendable _ in .readOnly(permission: "READ") }
            $0.pullRequestClient.findPullRequest = { @Sendable _ in
                Issue.record("A repository that isn't usable is never asked for its pull request")
                return nil
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        #expect(model.repositoryProblem == nil)

        await model.checkRepository()

        #expect(model.repositoryProblem == "Your GitHub account can't push to this repository.")
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequest == nil)
    }

    @Test("Usable with no pull request stored: the branch's pull request is adopted")
    func adoptsTheBranchsPullRequestWhenUsableAndNoneIsStored() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let pullRequestURL = URL(string: "https://github.com/acme/widgets/pull/42")!
        let lookedIn = LockIsolated<[URL]>([])

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.findPullRequest = { @Sendable worktree in
                lookedIn.withValue { $0.append(worktree) }
                return PullRequest(number: 42, url: pullRequestURL)
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await model.checkRepository()

        #expect(lookedIn.value == [FileManager.default.temporaryDirectory])
        #expect(model.repositoryProblem == nil)
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequestNumber == 42)
        #expect(row.pullRequest == pullRequestURL)
    }

    @Test("Usable with no pull request stored, and none open from the branch: nothing is stored")
    func storesNothingWhenTheBranchHasNoPullRequest() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.findPullRequest = { @Sendable _ in nil }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await model.checkRepository()

        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequest == nil)
    }

    @Test("Usable with a pull request stored: no pull request is looked for")
    func looksForNothingWhenAPullRequestIsStored() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let stored = URL(string: "https://github.com/acme/widgets/pull/42")!
        try database.setPullRequest(workflowID: workflowID, number: 42, url: stored, now: fixedDate)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.pullRequestClient.checkRepository = { @Sendable _ in .usable }
            $0.pullRequestClient.findPullRequest = { @Sendable _ in
                Issue.record("A stored pull request is never looked for again")
                return nil
            }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }

        await model.checkRepository()

        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequest == stored)
    }

    @Test("A pull request made in the browser is adopted once a re-check finds the repository usable")
    func adoptsOnARecheckOnceUsable() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(0)
        try Self.seedWorkflow(database, workflowID: workflowID)
        let compareURL = URL(string: "https://github.com/acme/widgets/compare/main...feature?expand=1")!
        let pullRequestURL = URL(string: "https://github.com/acme/widgets/pull/7")!
        let check = LockIsolated<RepositoryCheck>(.noConnection(.unavailable(.notFound)))
        let checks = LockIsolated(0)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.compareURL = { @Sendable _ in compareURL }
            $0.pullRequestClient.checkRepository = { @Sendable _ in
                checks.withValue { $0 += 1 }
                return check.value
            }
            $0.pullRequestClient.findPullRequest = { @Sendable _ in PullRequest(number: 7, url: pullRequestURL) }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
        await model.checkRepository()
        #expect(await model.openPullRequest() == compareURL)

        // gh gets fixed in Settings; coming back re-checks.
        check.setValue(.usable)
        await model.recheckRepositoryIfNotUsable()

        #expect(model.repositoryProblem == nil)
        let row = try #require(try await database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequestNumber == 7)
        #expect(row.pullRequest == pullRequestURL)

        // Once usable, coming back again checks nothing.
        await model.recheckRepositoryIfNotUsable()
        #expect(checks.value == 2)
    }

    // MARK: - Helpers

    private static func openSessionModel(
        database: any DatabaseWriter,
        workflowID: UUID,
        _ configure: (inout DependencyValues) -> Void = { _ in }
    ) -> ValidateModel {
        withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            configure(&$0)
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
    }

    /// A Persona's finished review linked to its read-only `validate` Session, whose one Turn ran the
    /// review prompt.
    private static func seedReviewedPersona(
        _ database: any DatabaseWriter, workflowID: UUID, kind: String, sessionID: UUID,
        status: String = "reviewed", summary: String? = "The code reads cleanly."
    ) throws {
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/worktree",
                    mode: AgentMode.readOnly.rawValue, kind: SessionKind.validate.rawValue, issueNumber: nil,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(), sessionID: sessionID, userPrompt: ValidateModel.reviewPrompt,
                    finalAnswer: "Done.", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try ReviewRow.insert {
                ReviewRow(
                    id: UUID(), workflowID: workflowID, kind: kind, status: status, summary: summary,
                    sessionID: sessionID, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Condition never held")
    }

    /// A fresh Workflow directory, holding the hidden PRD when `prd` is given.
    private static func makeWorkflowDirectory(prd: String?) throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("ValidateModelTests-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        if let prd {
            let url = workflowPRDURL(in: directory)
            try FileManager.default.createDirectory(
                at: url.deletingLastPathComponent(), withIntermediateDirectories: true
            )
            try prd.write(to: url, atomically: true, encoding: .utf8)
        }
        return directory
    }

    private static func makeModel(
        database: any DatabaseWriter,
        workflowID: UUID,
        workflowDirectory: URL = FileManager.default.temporaryDirectory
    ) -> ValidateModel {
        withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: workflowDirectory
            ))
        }
    }

    /// A worktree's branch as the git steps of a push see it: checked out on `currentBranch` (the
    /// `UUID(0)` Workflow's original `hercules/00000000` unless told otherwise), with `existing` branches
    /// already taken. Records the collision checks and the steps in call order.
    private final class GitSteps: Sendable {
        let currentBranch: LockIsolated<String>
        let existing: Set<String>
        let checked = LockIsolated<[String]>([])
        let steps = LockIsolated<[String]>([])

        init(currentBranch: String = "hercules/00000000", existing: Set<String> = []) {
            self.currentBranch = LockIsolated(currentBranch)
            self.existing = existing
        }
    }

    private static func makeModel(database: any DatabaseWriter, workflowID: UUID, git: GitSteps) -> ValidateModel {
        withDependencies {
            $0.defaultDatabase = database
            $0.date.now = fixedDate
            $0.worktreeClient.currentBranch = { @Sendable _ in git.currentBranch.value }
            $0.worktreeClient.branchExists = { @Sendable _, branch in
                git.checked.withValue { $0.append(branch) }
                return git.existing.contains(branch)
            }
            $0.worktreeClient.renameBranch = { @Sendable _, branch in
                git.steps.withValue { $0.append("rename \(branch)") }
                git.currentBranch.setValue(branch)
            }
            $0.worktreeClient.rebaseOntoBase = { @Sendable _ in git.steps.withValue { $0.append("rebase") } }
            $0.worktreeClient.push = { @Sendable _ in git.steps.withValue { $0.append("push") } }
        } operation: {
            ValidateModel(context: WorkflowContext(
                workflowID: workflowID, database: database,
                worktree: FileManager.default.temporaryDirectory,
                workflowDirectory: FileManager.default.temporaryDirectory
            ))
        }
    }

    private static func seedIssue(
        _ database: any DatabaseWriter, workflowID: UUID, number: Int, status: String
    ) throws {
        try database.write { db in
            try IssueRow.insert {
                IssueRow(
                    id: UUID(), workflowID: workflowID, number: number, title: "Issue \(number)",
                    status: status, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    /// Runs a Persona inside a uuid scope (so the Store writes resolve `\.uuid`, which the live generator
    /// supplies in production but tests forbid) and awaits the run task to completion.
    private static func runScoped(_ model: ValidateModel, _ persona: ReviewPersona) async {
        let task: Task<Void, Never>? = await withDependencies {
            $0.uuid = .incrementing
        } operation: {
            model.run(persona)
            return model.runTasks.withValue { $0[persona] }
        }
        await task?.value
    }

    /// Stands in for the live client's `start`, recording the `validate` Session and its Turn, and — when
    /// `submitting` is given — the Summary a `submit_review` call during the Turn writes onto the Review.
    /// `request` is optional so a hanging stub can pass nil.
    private static func startSession(
        for request: StartRequest?, id: UUID, submitting summary: String?, finalAnswer: String = ""
    ) async throws -> Session {
        // Mirror the live client: record under the caller-supplied `sessionID` when present, so the
        // forward-link the model wrote before the run matches the Session this records the Turn under.
        let sessionID = request?.sessionID ?? id
        if let request {
            try await request.database.write { db in
                try SessionRow.insert {
                    SessionRow(
                        id: sessionID, workflowID: request.workflowID, worktreePath: request.worktree.path,
                        mode: request.mode.rawValue, kind: request.kind.rawValue,
                        issueNumber: nil, createdAt: fixedDate, updatedAt: fixedDate
                    )
                }
                .execute(db)
                try TurnRow.insert {
                    TurnRow(
                        id: UUID(), sessionID: sessionID, userPrompt: request.prompt,
                        finalAnswer: finalAnswer, createdAt: fixedDate, updatedAt: fixedDate
                    )
                }
                .execute(db)
            }
            if let summary {
                try request.database.submitReviewSummary(
                    workflowID: request.workflowID, sessionID: sessionID, summary: summary, now: fixedDate
                )
            }
            return Session(
                id: Session.ID(rawValue: sessionID), worktree: request.worktree, mode: request.mode,
                kind: request.kind, addDirs: request.addDirs
            )
        }
        return Session(
            id: Session.ID(rawValue: sessionID), worktree: FileManager.default.temporaryDirectory,
            mode: .readOnly, kind: .validate
        )
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ValidateModelTests-\(UUID().uuidString)", isDirectory: true)
        return try openWorkflowDatabase(at: dir)
    }

    private static func seedWorkflow(
        _ database: any DatabaseWriter, workflowID: UUID, title: String = "", slug: String = ""
    ) throws {
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(
                    id: workflowID, repoPath: "/repo", title: title, slug: slug,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func seedReview(
        _ database: any DatabaseWriter, workflowID: UUID, kind: String, status: String, summary: String? = nil
    ) throws {
        try database.write { db in
            try ReviewRow.insert {
                ReviewRow(
                    id: UUID(), workflowID: workflowID, kind: kind, status: status, summary: summary,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func review(
        _ database: any DatabaseWriter, workflowID: UUID, kind: String
    ) throws -> ReviewRow? {
        try database.read { db in
            try ReviewRow
                .where { $0.workflowID.eq(workflowID) && $0.kind.eq(kind) }
                .fetchOne(db)
        }
    }
}
