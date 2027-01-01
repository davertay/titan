import Agent
import DAGGraphUI
import Dependencies
import Foundation
import Skills
import SQLiteData
import Store
import Testing

@testable import Allocate
@testable import Chat

private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

@MainActor
@Suite("AllocateModel")
struct AllocateModelTests {

    // MARK: - Material wiring

    @Test
    func toIssuesSkillResolvesFromBundle() {
        let skill = loadSkill(.toIssues)
        #expect(skill.name == "to-issues")
        #expect(skill.fileUrl.path.hasSuffix("skills/to-issues/SKILL.md"))
        #expect(skill.folderUrl == skill.fileUrl.deletingLastPathComponent())
        #expect(FileManager.default.fileExists(atPath: skill.fileUrl.path))
    }

    @Test
    func toPrdSkillResolvesFromBundle() {
        let skill = loadSkill(.toPrd)
        #expect(skill.name == "to-prd")
        #expect(skill.fileUrl.path.hasSuffix("skills/to-prd/SKILL.md"))
        #expect(skill.folderUrl == skill.fileUrl.deletingLastPathComponent())
        #expect(FileManager.default.fileExists(atPath: skill.fileUrl.path))
    }

    // MARK: - propose

    @Test
    func proposeRunsOneReadOnlyAllocateTurnWithBothArtifactsAndSkillButNoWriter() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let prdPath = AllocateModel.prdURL(in: workflowDirectory).path
        let designPath = Self.artifactPath(workflowDirectory, "phases/design/summary.md")
        try Self.seedWorkflow(database)
        // The PRD is a hidden file the PRD Turn writes, not a Phase — present it at its fixed path.
        try Self.writePRDFile(workflowDirectory)
        try Self.seedCompletedPhase(database, kind: "design", artifactPath: designPath, id: UUID(-3))
        let skill = loadSkill(.toIssues)
        let captured = LockIsolated<StartRequest?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                captured.setValue(request)
                return try await Self.startSession(for: request, id: UUID(100))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.propose()
        await model.runTask?.value

        let request = try #require(captured.value)
        #expect(request.mode == .readOnly)
        #expect(request.worktree == URL(fileURLWithPath: "/repo"))
        #expect(request.workflowID == UUID(-1))
        #expect(request.kind == .allocate)
        #expect(request.skill == skill)
        #expect(request.prompt == AllocateModel.proposePrompt(prdPath: prdPath, designPath: designPath))
        #expect(request.origin == .host(label: "Propose Issues"))
        // Both Artifacts attached as one bundle, listed by relative `phases/...` paths.
        let inputs = try #require(request.inputs)
        #expect(inputs.root == workflowDirectory)
        #expect(inputs.relativePaths == ["phases/prd/prd.md", "phases/design/summary.md"])
        // The propose/chat Turn is writer-free: `create_issue` is switched on only by the
        // acceptAndWrite() commit Turn.
        #expect(request.switchedOnTool == nil)
        #expect(model.engine.errorText == nil)
        #expect(!model.engine.isRunning)
    }

    @Test
    func proposeAttachesTheDesignSummaryAloneWhenNoPRDWasWritten() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let designPath = Self.artifactPath(workflowDirectory, "phases/design/summary.md")
        try Self.seedWorkflow(database)
        // No PRD file was written (e.g. propose called before any PRD Turn) — only the summary is fed.
        try Self.seedCompletedPhase(database, kind: "design", artifactPath: designPath, id: UUID(-3))
        let captured = LockIsolated<StartRequest?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                captured.setValue(request)
                return try await Self.startSession(for: request, id: UUID(100))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.propose()
        await model.runTask?.value

        let request = try #require(captured.value)
        // The PRD-less prompt is used, and only the Design summary is attached.
        #expect(request.prompt == AllocateModel.proposePrompt(prdPath: nil, designPath: designPath))
        let inputs = try #require(request.inputs)
        #expect(inputs.root == workflowDirectory)
        #expect(inputs.relativePaths == ["phases/design/summary.md"])
        #expect(model.engine.errorText == nil)
        #expect(!model.engine.isRunning)
    }

    @Test
    func proposeWritesNoIssues() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.writePRDFile(workflowDirectory)
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                try await Self.startSession(for: request, id: UUID(100))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.propose()
        await model.runTask?.value

        let issues = try await database.read { db in try IssueRow.fetchAll(db) }
        #expect(issues.isEmpty)
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase == nil)
    }

    // MARK: - Big path (PRD checkpoint → fresh carve)

    @Test
    func bridgeAndProposeRunsPRDTurnThenAutoProposesWithoutCommitting() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let designPath = Self.artifactPath(workflowDirectory, "phases/design/summary.md")
        let prdURL = AllocateModel.prdURL(in: workflowDirectory)
        try Self.seedWorkflow(database)
        // The live grill sits in the `.design` slot for the PRD Turn to resume; the completed Design Phase
        // supplies the summary the auto-propose reads.
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(database, kind: "design", artifactPath: designPath, id: UUID(-3))
        let toIssues = loadSkill(.toIssues)
        let toPrd = loadSkill(.toPrd)
        let prdTurn = LockIsolated<SendRequest?>(nil)
        let proposeTurn = LockIsolated<StartRequest?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // The PRD Turn resumes the `.design` grill; stub the write_artifact child by leaving a
                // non-empty prd.md so the completion gate passes and the auto-propose finds the bridge.
                prdTurn.setValue(request)
                try Self.writePRDFile(workflowDirectory)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                proposeTurn.setValue(request)
                return try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        #expect(model.isBridgeAvailable)
        model.bridgeAndPropose()
        await model.runTask?.value

        // Step 1 — the PRD Turn resumes the `.design` Session under the to-prd Skill with write_artifact
        // switched on and targeting prd.md, no documents fed (the grill is the context).
        let prd = try #require(prdTurn.value)
        #expect(prd.session.id.rawValue == UUID(100))
        #expect(prd.session.kind == .design)
        #expect(prd.skill == toPrd)
        #expect(prd.prompt == AllocateModel.prdPrompt)
        #expect(prd.origin == .host(label: "Generate PRD"))
        #expect(prd.inputs == nil)
        #expect(prd.switchedOnTool == .writeArtifact(prdURL))

        // Step 2 — the auto-propose is a fresh `.allocate` Session under the to-issues Skill reading
        // prd.md + summary.md as an input bundle, writer-free.
        let propose = try #require(proposeTurn.value)
        #expect(propose.kind == .allocate)
        #expect(propose.skill == toIssues)
        #expect(propose.prompt == AllocateModel.proposePrompt(prdPath: prdURL.path, designPath: designPath))
        #expect(propose.origin == .host(label: "Propose Issues"))
        let inputs = try #require(propose.inputs)
        #expect(inputs.root == workflowDirectory)
        #expect(inputs.relativePaths == ["phases/prd/prd.md", "phases/design/summary.md"])
        #expect(propose.switchedOnTool == nil)

        // No commit: no Issues written and the allocate Phase is not completed.
        let issues = try await database.read { db in try IssueRow.fetchAll(db) }
        #expect(issues.isEmpty)
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase == nil)
        #expect(model.engine.errorText == nil)
        #expect(!model.isBusy)
    }

    @Test
    func bridgeAndProposeSurfacesErrorAndSkipsProposeWhenPRDTurnWritesNothing() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        // A prior committed Issue that a failed bridge must leave untouched.
        try Self.seedIssue(database, id: UUID(-10), number: 1, title: "Good issue")
        let proposeStarted = LockIsolated(false)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // The PRD Turn returns without ever calling write_artifact — no prd.md appears.
                try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                proposeStarted.setValue(true)
                return try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.bridgeAndPropose()
        await model.runTask?.value

        // The unwritten PRD short-circuits before the auto-propose, and the error is surfaced.
        #expect(!proposeStarted.value)
        #expect(model.engine.errorText != nil)
        #expect(model.prdSavedURL == nil)
        // The prior Issue set and Phase state are fully intact.
        let current = try await database.read { db in
            try WorkflowIssuesRequest(workflowID: UUID(-1)).fetch(db)
        }
        #expect(current.map(\.title) == ["Good issue"])
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase == nil)
        #expect(!model.isBusy)
    }

    // MARK: - The PRD Turn's questions

    private static let seamsQuestion = Question(
        header: "Test seams",
        question: "Do these seams match your expectations?",
        options: [Question.Option(label: "Yes", description: "Use the three existing seams")]
    )

    /// The PRD Turn resumes the attended Design Session, so it can ask — and the progress panel is the
    /// only surface on screen while it runs. The question must land there and its answer must reach the
    /// blocked call, or the Turn wedges with nobody able to answer it.
    @Test
    func aPRDTurnQuestionWaitsOnTheProgressPanelAndItsAnswerCarriesTheTurnOn() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        let question = Self.seamsQuestion
        let delivered = LockIsolated<Answer?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([question])
                delivered.setValue(answer)
                try Self.writePRDFile(workflowDirectory)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.bridgeAndPropose()
        try await Self.eventually { model.isAwaitingPRDAnswer }
        #expect(model.isGeneratingPRD)

        let card = try #require(model.prdEngine.pendingQuestion)
        #expect(card.questions == [question])
        card.toggle("Yes", at: 0)
        card.submit()
        await model.runTask?.value

        #expect(delivered.value == .answered([QuestionAnswer(header: "Test seams", selected: ["Yes"])]))
        #expect(!model.isAwaitingPRDAnswer)
        #expect(model.engine.errorText == nil)
        #expect(model.prdSavedURL != nil)
        #expect(model.hasProposed)
        #expect(!model.isBusy)
    }

    /// The two controls that decline the PRD Turn's question: the card's own Cancel, and the toolbar's
    /// Stop, which reaches Allocate as ``AllocateModel/cancel()``.
    enum PRDDeclineControl: CaseIterable, Sendable {
        case cardCancel
        case toolbarStop
    }

    /// Declining the PRD Turn's question means "don't guess for me": the Turn is stopped, no PRD is
    /// written, nothing is proposed, and the error says the question was declined rather than blaming
    /// the agent for not calling the writer. Either control does it, and either way the call gets its
    /// dismissal before the Turn is stopped.
    @Test(arguments: PRDDeclineControl.allCases)
    func decliningThePRDTurnsQuestionStopsItWithoutAPRDAndSaysSo(_ control: PRDDeclineControl) async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        let question = Self.seamsQuestion
        let delivered = LockIsolated<Answer?>(nil)
        let proposeStarted = LockIsolated(false)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.continuousClock = ImmediateClock()
            $0.agentClient.send = { @Sendable request in
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([question])
                delivered.setValue(answer)
                // The Turn runs on after the dismissal, as a real one does: it is the stop that ends it.
                try await Task.sleep(for: .seconds(60))
                throw CancellationError()
            }
            $0.agentClient.start = { @Sendable request in
                proposeStarted.setValue(true)
                return try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.bridgeAndPropose()
        try await Self.eventually { model.isAwaitingPRDAnswer }
        let card = try #require(model.prdEngine.pendingQuestion)
        switch control {
        case .cardCancel: card.cancel()
        case .toolbarStop: model.cancel()
        }
        await model.runTask?.value

        #expect(delivered.value == .cancelled)
        #expect(model.engine.errorText == AllocateError.prdQuestionDeclined.errorDescription)
        #expect(!proposeStarted.value)
        #expect(model.prdSavedURL == nil)
        #expect(!model.isGeneratingPRD)
        #expect(!model.isBusy)
    }

    /// A stop leaves the engine refusing the stopped Turn's questions until its next Turn begins. The PRD
    /// Turn begins as one of `prdEngine`'s own Turns, so a run after a declined one can ask again and be
    /// answered, rather than having its question declined unseen.
    @Test
    func aPRDRunAfterADeclinedOneCanAskAgain() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        let question = Self.seamsQuestion
        let calls = LockIsolated(0)
        let delivered = LockIsolated<[Answer]>([])

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.continuousClock = ImmediateClock()
            $0.agentClient.send = { @Sendable request in
                let call = calls.withValue { $0 += 1; return $0 }
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([question])
                delivered.withValue { $0.append(answer) }
                guard call > 1 else {
                    try await Task.sleep(for: .seconds(60))
                    throw CancellationError()
                }
                try Self.writePRDFile(workflowDirectory)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.bridgeAndPropose()
        try await Self.eventually { model.isAwaitingPRDAnswer }
        model.cancel()
        await model.runTask?.value
        #expect(model.engine.errorText == AllocateError.prdQuestionDeclined.errorDescription)

        model.bridgeAndPropose()
        try await Self.eventually { model.isAwaitingPRDAnswer }
        let card = try #require(model.prdEngine.pendingQuestion)
        card.toggle("Yes", at: 0)
        card.submit()
        await model.runTask?.value

        #expect(delivered.value == [.cancelled, .answered([QuestionAnswer(header: "Test seams", selected: ["Yes"])])])
        #expect(model.engine.errorText == nil)
        #expect(model.prdSavedURL != nil)
    }

    /// The PRD Turn, the small-path carve and the Design screen all drive the one Design Session, and it
    /// runs one Turn at a time. While any Turn holds it, the actions that would start another lock rather
    /// than fail with a busy error.
    @Test
    func designSessionActionsLockWhileATurnHoldsTheSession() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.writePRDFile(workflowDirectory)
        // One stream per subscriber, as the live client hands out: each engine observes on its own.
        let subscribers = LockIsolated<[AsyncStream<Set<Session.ID>>.Continuation]>([])
        let publish = { (busy: Set<Session.ID>) in
            subscribers.withValue { for subscriber in $0 { subscriber.yield(busy) } }
        }

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.busySessions = {
                let (stream, continuation) = AsyncStream<Set<Session.ID>>.makeStream()
                subscribers.withValue { $0.append(continuation) }
                return stream
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        try await Self.eventually { subscribers.value.count == 3 }
        publish([])
        try await Self.eventually { model.isBridgeAvailable }
        #expect(model.isCarveAvailable)
        #expect(model.isRegeneratePRDAvailable)

        publish([Session.ID(rawValue: UUID(100))])
        try await Self.eventually { !model.isBridgeAvailable }
        #expect(!model.isCarveAvailable)
        #expect(!model.isRegeneratePRDAvailable)
        #expect(model.smallEngine.isComposerLocked)

        publish([])
        try await Self.eventually { model.isBridgeAvailable }
        #expect(model.isCarveAvailable)
        subscribers.withValue { for subscriber in $0 { subscriber.finish() } }
    }

    @Test
    func regeneratePRDResumesDesignWithToPrdSkillAndWriteArtifactOverrideThenReProposes() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let prdURL = AllocateModel.prdURL(in: workflowDirectory)
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        // A PRD already exists (an earlier bridge), so Regenerate is available; its old modification time
        // lets the gate see the rewrite advance.
        try Self.writePRDFile(workflowDirectory, modified: fixedDate)
        let prdTurn = LockIsolated<SendRequest?>(nil)
        let reProposed = LockIsolated(false)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                prdTurn.setValue(request)
                // The regenerated write advances the file's modification time past the old snapshot.
                try Self.writePRDFile(workflowDirectory)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                reProposed.setValue(true)
                return try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        #expect(model.isRegeneratePRDAvailable)
        model.regeneratePRD()
        await model.runTask?.value

        // The regenerate PRD Turn resumes `.design` under to-prd with the regenerate prompt and the same
        // write_artifact switch, then the auto-propose follows.
        let prd = try #require(prdTurn.value)
        #expect(prd.session.kind == .design)
        #expect(prd.skill == loadSkill(.toPrd))
        #expect(prd.prompt == AllocateModel.regeneratePRDPrompt)
        #expect(prd.origin == .host(label: "Regenerate PRD"))
        #expect(prd.switchedOnTool == .writeArtifact(prdURL))
        #expect(reProposed.value)
        #expect(model.engine.errorText == nil)
        #expect(!model.isBusy)
    }

    @Test
    func prdSavedURLReflectsTheWrittenBridgeFile() throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        // No bridge yet — there's nothing to point at.
        #expect(model.prdSavedURL == nil)

        // Once the PRD Turn has written the file, it resolves to it.
        try Self.writePRDFile(workflowDirectory)
        #expect(model.prdSavedURL == AllocateModel.prdURL(in: workflowDirectory))
    }

    /// The "PRD saved" banner shows on the big path once `prd.md` is written, and never on the small path
    /// — not even over a stale `prd.md` left by an earlier big-path run.
    @Test
    func prdBannerURLShowsOnTheBigPathOnceThePRDIsWritten() throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        model.fork = .big

        #expect(model.prdBannerURL == nil)

        try Self.writePRDFile(workflowDirectory)
        #expect(model.prdBannerURL == AllocateModel.prdURL(in: workflowDirectory))

        model.fork = .small
        #expect(model.prdSavedURL != nil)
        #expect(model.prdBannerURL == nil)
    }

    /// While a PRD Turn runs the progress panel owns the screen, so the banner stands down over the old
    /// `prd.md` and comes back once the regenerated one is written.
    @Test
    func prdBannerURLIsHiddenWhileThePRDIsGenerating() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        try Self.writePRDFile(workflowDirectory, modified: fixedDate)
        let question = Self.seamsQuestion

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // Holds the PRD Turn open on a question so the in-progress state can be observed.
                let onQuestion = try #require(request.onQuestion)
                _ = await onQuestion([question])
                try Self.writePRDFile(workflowDirectory)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        model.fork = .big
        #expect(model.prdBannerURL == AllocateModel.prdURL(in: workflowDirectory))

        model.regeneratePRD()
        try await Self.eventually { model.isAwaitingPRDAnswer }
        #expect(model.isGeneratingPRD)
        #expect(model.prdSavedURL != nil)
        #expect(model.prdBannerURL == nil)

        let card = try #require(model.prdEngine.pendingQuestion)
        card.toggle("Yes", at: 0)
        card.submit()
        await model.runTask?.value

        #expect(!model.isGeneratingPRD)
        #expect(model.prdBannerURL == AllocateModel.prdURL(in: workflowDirectory))
    }

    // MARK: - PRD checkpoint progress activity

    @Test
    func prdActivityIsNilUntilTheCheckpointTurnLands() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        // The completed Design Phase supplies the cutover boundary (`fixedDate`).
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        // Only a pre-boundary grill Turn exists — the checkpoint Turn hasn't spun up yet.
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-30), sessionID: UUID(100), userPrompt: "grill",
                    createdAt: fixedDate.addingTimeInterval(-10), updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.$prdActivityCounts.load()

        // No post-boundary Turn → no activity, so the panel shows a bare spinner rather than a grill count.
        #expect(model.prdActivity == nil)
    }

    @Test
    func prdActivityFreezesElapsedAndShowsCostOnceTheCheckpointFinalizes() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        // A grill Turn before the boundary, and a finalized checkpoint Turn after it. ACP reports the
        // Session's cumulative cost, so the checkpoint's own cost is what it added to the grill's.
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-30), sessionID: UUID(100), userPrompt: "grill", costAmount: 0.25,
                    costCurrency: "USD", createdAt: fixedDate.addingTimeInterval(-10), updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        try await Self.seedCheckpointTurn(
            database, sessionID: UUID(100), turnID: UUID(-40),
            createdAt: fixedDate.addingTimeInterval(5), durationMs: 83_000, cumulativeCostUSD: 0.75
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.$prdActivityCounts.load()

        // The PRD engine is idle, so this is the finalized presentation: elapsed frozen at the run's
        // duration, and cost shown.
        let activity = try #require(model.prdActivity)
        #expect(!activity.isRunning)
        #expect(activity.tools == 12)
        #expect(activity.steps == 5)  // 4 message runs + 1 thought run
        #expect(activity.elapsed == .milliseconds(83_000))
        #expect(activity.cost == 0.5)
    }

    @Test
    func prdActivityHidesCostAndUsesTheLiveClockWhileTheCheckpointRuns() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(
            database, kind: "design",
            artifactPath: Self.artifactPath(workflowDirectory, "phases/design/summary.md"), id: UUID(-3)
        )
        try await Self.seedCheckpointTurn(
            database, sessionID: UUID(100), turnID: UUID(-40),
            createdAt: fixedDate.addingTimeInterval(5), durationMs: 83_000, cumulativeCostUSD: 0.42
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.$prdActivityCounts.load()
        // Mark the PRD Turn mid-flight, as `runBridge` does.
        model.prdEngine.isRunning = true

        let activity = try #require(model.prdActivity)
        #expect(activity.isRunning)
        // Live counts still show, but cost is withheld until the run finalizes…
        #expect(activity.tools == 12)
        #expect(activity.steps == 5)
        #expect(activity.cost == nil)
        // …and elapsed derives from the live clock, not the frozen duration. The clock hasn't ticked in
        // this test, so it reads a floored zero rather than the 83s duration.
        #expect(activity.elapsed == .seconds(0))
    }

    // MARK: - acceptAndWrite

    @Test
    func acceptAndWriteSwitchesOnCreateIssueClearsPriorIssuesAfterSuccessAndCompletesPhase() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        // A prior committed Issue and Allocate Session, as found when reopening after a propose/accept.
        try Self.seedIssue(database, id: UUID(-10), number: 1, title: "Stale issue")
        try Self.seedSession(database, id: UUID(100))
        let priorLiveAtCommit = LockIsolated<Bool?>(nil)
        let committedSwitch = LockIsolated<TurnTool?>(nil)
        let committedAsksUser = LockIsolated(false)
        let committedOrigin = LockIsolated<TurnOrigin?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // Transactional ordering: the prior Issue is still live while the commit Turn runs; it is
                // soft-deleted only once this write has succeeded.
                let priorLive = try await request.database.read { db in
                    try !(IssueRow.find(UUID(-10)).fetchOne(db)?.isDeleted ?? true)
                }
                priorLiveAtCommit.setValue(priorLive)
                committedSwitch.setValue(request.switchedOnTool)
                committedAsksUser.setValue(request.onQuestion != nil)
                committedOrigin.setValue(request.origin)
                // The MCP child's out-of-process writes are stubbed by seeding fresh rows.
                try await Self.seedIssues(request.database, count: 2)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        #expect(model.isAcceptAvailable)
        model.acceptAndWrite()
        await model.runTask?.value

        // The prior Issue was still live while the commit Turn ran.
        #expect(priorLiveAtCommit.value == true)
        // `create_issue` is switched on, for this commit Turn alone (ADR 0012).
        #expect(committedSwitch.value == .createIssue)
        // The user is watching the commit, so `ask_user` is switched on beside it.
        #expect(committedAsksUser.value)
        #expect(committedOrigin.value == .host(label: "Accept & Write Issues"))
        // The prior Issue is soft-deleted only after the write succeeded, leaving just the new set.
        let prior = try await database.read { db in try IssueRow.find(UUID(-10)).fetchOne(db) }
        #expect(prior?.isDeleted == true)
        let current = try await database.read { db in
            try WorkflowIssuesRequest(workflowID: UUID(-1)).fetch(db)
        }
        #expect(current.map(\.number) == [1, 2])
        // The Phase is complete with a null Artifact path.
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase?.status == "complete")
        #expect(phase?.artifactPath == nil)
        #expect(model.engine.errorText == nil)
        #expect(!model.engine.isRunning)
    }

    @Test
    func acceptAndWriteLeavesPriorIssuesIntactWhenCommitTurnThrows() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedIssue(database, id: UUID(-10), number: 1, title: "Good issue")
        try Self.seedSession(database, id: UUID(100))

        struct CommitFailed: Error {}

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable _ in
                // A failed/crashed commit Turn throws out of runTurn before any delete/complete.
                throw CommitFailed()
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.acceptAndWrite()
        await model.runTask?.value

        // The prior set is fully intact, and the Phase is not completed.
        let current = try await database.read { db in
            try WorkflowIssuesRequest(workflowID: UUID(-1)).fetch(db)
        }
        #expect(current.map(\.title) == ["Good issue"])
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase == nil)
        #expect(model.engine.errorText != nil)
        #expect(!model.engine.isRunning)
    }

    @Test
    func acceptAndWriteLeavesPriorIssuesIntactWhenCommitWroteNoIssues() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedIssue(database, id: UUID(-10), number: 1, title: "Good issue")
        try Self.seedSession(database, id: UUID(100))

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // The commit Turn returns without writing any Issue.
                try await Self.resumeSession(for: request, turnID: UUID(201))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.acceptAndWrite()
        await model.runTask?.value

        // An empty write leaves the prior set intact and does not complete the Phase.
        let current = try await database.read { db in
            try WorkflowIssuesRequest(workflowID: UUID(-1)).fetch(db)
        }
        #expect(current.map(\.title) == ["Good issue"])
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase == nil)
        #expect(!model.engine.isRunning)
    }

    // MARK: - The small/big fork

    @Test
    func forkDefaultsToBigAndCanBeReChosen() throws {
        let database = try Self.makeDatabase()
        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: Self.makeWorkflowDirectory(), database: database)
        }

        // With no grill recommendation, the fork falls to the static default.
        #expect(model.fork == .big)
        #expect(model.activeEngine === model.engine)

        // Re-opening Allocate lets the user re-choose the fork (small ↔ big).
        model.fork = .small
        #expect(model.activeEngine === model.smallEngine)
        model.fork = .big
        #expect(model.activeEngine === model.engine)
    }

    // MARK: - The small/big recommendation (sentinel carrier)

    @Test
    func sentinelOnClosingGrillMessagePreselectsBigForkAndSurfacesRationale() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        // The grill's closing verdict: a `true` sentinel recommends the big/PRD path.
        try Self.seedClosingGrillMessage(
            database, sessionID: UUID(100), turnID: UUID(-50),
            text: """
                This touches several surfaces and carries real migration risk — it earns a PRD checkpoint.

                <!-- prd_recommended: true -->
                """
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.smallEngine.$conversation.load()

        // The sentinel drives the recommendation and pre-selects the fork…
        #expect(model.recommendation?.fork == .big)
        #expect(model.fork == .big)
        // …and the rationale surfaced beside the choices is the verdict with the sentinel line stripped.
        #expect(
            model.recommendation?.rationale
                == "This touches several surfaces and carries real migration risk — it earns a PRD checkpoint."
        )
    }

    @Test
    func sentinelOnClosingGrillMessagePreselectsSmallForkWhenPRDNotRecommended() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        // A `false` sentinel recommends the small path — and must override the static `.big` default, so
        // asserting `.small` proves the recommendation drove the fork, not the fallback.
        try Self.seedClosingGrillMessage(
            database, sessionID: UUID(100), turnID: UUID(-50),
            text: """
                A small, contained change — carve it straight from this conversation.

                <!-- prd_recommended: false -->
                """
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.smallEngine.$conversation.load()

        #expect(model.recommendation?.fork == .small)
        #expect(model.fork == .small)
        #expect(model.recommendation?.rationale == "A small, contained change — carve it straight from this conversation.")
    }

    @Test
    func rationaleStripsTheWorkflowNameSentinelsToo() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        // The grill names the Workflow in two more sentinels above `prd_recommended`.
        try Self.seedClosingGrillMessage(
            database, sessionID: UUID(100), turnID: UUID(-50),
            text: """
                A small, contained change — carve it straight from this conversation.

                <!-- workflow_title: Human-readable PR branch naming -->
                <!-- Workflow_Slug = human-readable-pr-branches -->
                <!-- prd_recommended: false -->
                """
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.smallEngine.$conversation.load()

        #expect(model.fork == .small)
        #expect(model.recommendation?.rationale == "A small, contained change — carve it straight from this conversation.")
    }

    @Test
    func missingSentinelHidesRecommendationAndAppliesStaticDefault() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        // A closing message with a human-readable verdict but no parseable sentinel — an older grill, or one
        // that never emitted it. The verdict never blocks the user; Allocate simply shows no recommendation.
        try Self.seedClosingGrillMessage(
            database, sessionID: UUID(100), turnID: UUID(-50),
            text: "This feels like a fairly big job to me, but I did not tag a recommendation."
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.smallEngine.$conversation.load()

        // No recommendation surfaces, and the fork falls back to the plain static default.
        #expect(model.recommendation == nil)
        #expect(model.fork == AllocateModel.defaultFork)
    }

    @Test
    func userForkOverrideWinsOverTheRecommendation() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        // The grill recommends big…
        try Self.seedClosingGrillMessage(
            database, sessionID: UUID(100), turnID: UUID(-50),
            text: "A large, tangled job — take the PRD checkpoint.\n\n<!-- prd_recommended: true -->"
        )

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.smallEngine.$conversation.load()
        #expect(model.fork == .big)

        // …but the user's judgement wins the moment they flip the picker, and the recommendation still reads.
        model.fork = .small
        #expect(model.fork == .small)
        #expect(model.recommendation?.fork == .big)
    }

    // MARK: - Small path (live carve)

    @Test
    func carveResumesTheDesignSessionWithToIssuesSkillAndNoInputDocuments() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        // A live grill Session sits in the `.design` slot for the small path to resume.
        try Self.seedDesignSession(database, id: UUID(100))
        let skill = loadSkill(.toIssues)
        let captured = LockIsolated<SendRequest?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.fork = .small
        #expect(model.isCarveAvailable)
        model.carve()
        await model.runTask?.value

        let request = try #require(captured.value)
        // A resume (send, not start) of the existing `.design` Session under the to-issues Skill…
        #expect(request.session.id.rawValue == UUID(100))
        #expect(request.session.kind == .design)
        #expect(request.skill == skill)
        // …with no PRD/Design documents attached — the live grill *is* the context…
        #expect(request.inputs == nil)
        // …and writer-free: only acceptAndWrite() switches `create_issue` on.
        #expect(request.switchedOnTool == nil)
        #expect(request.prompt == AllocateModel.carvePrompt)
        #expect(request.origin == .host(label: "Carve Issues from the grill"))
        #expect(model.smallEngine.errorText == nil)
        #expect(!model.smallEngine.isRunning)
    }

    @Test
    func carveTurnsHideTheGrillTurnsBeforeTheCutoverBoundary() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        let boundary = fixedDate.addingTimeInterval(10)
        try await database.write { db in
            // A grill Turn before the boundary; the finalization completed `design` at `boundary`; then a
            // carve Turn after it — all in the shared `.design` Session.
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-30), sessionID: UUID(100), userPrompt: "grill turn",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try PhaseRow.insert {
                PhaseRow(
                    id: UUID(-2), workflowID: UUID(-1), kind: "design", status: "complete",
                    artifactPath: "/wf/phases/design/summary.md", createdAt: fixedDate, updatedAt: boundary
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-40), sessionID: UUID(100), userPrompt: "carve turn",
                    createdAt: boundary.addingTimeInterval(1), updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        try await model.$designPhase.load()
        try await model.smallEngine.$conversation.load()

        // The boundary is the completed `design` Phase's completion instant.
        #expect(model.cutoverBoundary == boundary)
        // The grill Turn is hidden; only the carve Turn shows, so Allocate reads as a clean new Phase.
        #expect(model.carveTurns.map(\.prompt) == ["carve turn"])
    }

    @Test
    func acceptAndWriteOnSmallPathCommitsOnTheDesignSessionAndCompletesAllocate() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        // A prior committed Issue plus the live grill `.design` Session the small path resumes.
        try Self.seedIssue(database, id: UUID(-10), number: 1, title: "Stale issue")
        try Self.seedDesignSession(database, id: UUID(100))
        let committedKind = LockIsolated<SessionKind?>(nil)
        let committedSwitch = LockIsolated<TurnTool?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                committedKind.setValue(request.session.kind)
                committedSwitch.setValue(request.switchedOnTool)
                try await Self.seedIssues(request.database, count: 2)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.fork = .small
        #expect(model.isAcceptAvailable)
        model.acceptAndWrite()
        await model.runTask?.value

        // The commit resumed the `.design` Session yet completes the `allocate` Phase — SessionKind and
        // Phase are independent.
        #expect(committedKind.value == .design)
        #expect(committedSwitch.value == .createIssue)
        // Transactional: the prior Issue is soft-deleted only after the write succeeded.
        let prior = try await database.read { db in try IssueRow.find(UUID(-10)).fetchOne(db) }
        #expect(prior?.isDeleted == true)
        let current = try await database.read { db in
            try WorkflowIssuesRequest(workflowID: UUID(-1)).fetch(db)
        }
        #expect(current.map(\.number) == [1, 2])
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase?.status == "complete")
        #expect(model.smallEngine.errorText == nil)
        #expect(!model.smallEngine.isRunning)
    }

    @Test
    func acceptAndWriteOnSmallPathLeavesPriorIssuesIntactWhenCommitWroteNoIssues() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedIssue(database, id: UUID(-10), number: 1, title: "Good issue")
        try Self.seedDesignSession(database, id: UUID(100))

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // The carve commit Turn returns without writing any Issue.
                try await Self.resumeSession(for: request, turnID: UUID(201))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.fork = .small
        model.acceptAndWrite()
        await model.runTask?.value

        // An empty write leaves the prior set intact and does not complete the Phase.
        let current = try await database.read { db in
            try WorkflowIssuesRequest(workflowID: UUID(-1)).fetch(db)
        }
        #expect(current.map(\.title) == ["Good issue"])
        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("allocate") }.fetchOne(db)
        }
        #expect(phase == nil)
        #expect(!model.smallEngine.isRunning)
    }

    // MARK: - Reactive rediscovery of the grill Session

    @Test
    func forkButtonsUnlockWhenTheGrillSessionAppearsAfterConstruction() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        // Built at window-open, before the grill has created its `.design` Session — the ordering that
        // left both fork buttons disabled when the design-resuming engines only looked once, at init.
        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }
        #expect(!model.isCarveAvailable)
        #expect(!model.isBridgeAvailable)

        // The Design grill then starts the shared `.design` Session.
        try Self.seedDesignSession(database, id: UUID(100))
        try await model.smallEngine.$existingSessionRow.load()
        try await model.prdEngine.$existingSessionRow.load()

        // Both forks resume it now, so their kick-off buttons enable — no reopening the Workflow.
        #expect(model.isCarveAvailable)
        #expect(model.isBridgeAvailable)
    }

    // MARK: - Composer gating

    @Test
    func composerIsWithheldInBothForkIntakeStates() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        // The live grill exists so the engines resume it, but nothing has been carved or proposed yet.
        try Self.seedDesignSession(database, id: UUID(100))
        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        // Small: the composer is withheld until the carve is kicked off.
        model.fork = .small
        #expect(model.isSmallIntake)
        #expect(!model.showsComposer)

        // Big: the composer is withheld until the PRD is done and the auto-propose Session begins.
        model.fork = .big
        #expect(model.isIntake)
        #expect(!model.showsComposer)
    }

    @Test
    func composerAppearsOnceTheSmallPathCarveHasRun() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                try await Self.resumeSession(for: request, turnID: UUID(201))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.fork = .small
        #expect(!model.showsComposer)  // intake — nothing carved yet

        model.carve()
        await model.runTask?.value
        try await model.smallEngine.$conversation.load()

        // The carve Turn now populates the transcript, so the composer accompanies it.
        #expect(!model.isSmallIntake)
        #expect(model.showsComposer)
    }

    @Test
    func composerAppearsOnTheBigPathOnlyAfterTheProposeSessionBegins() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let designPath = Self.artifactPath(workflowDirectory, "phases/design/summary.md")
        try Self.seedWorkflow(database)
        try Self.seedDesignSession(database, id: UUID(100))
        try Self.seedCompletedPhase(database, kind: "design", artifactPath: designPath, id: UUID(-3))
        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                // The PRD Turn resumes the grill; leave a non-empty prd.md so the completion gate passes.
                try Self.writePRDFile(workflowDirectory)
                return try await Self.resumeSession(for: request, turnID: UUID(201))
            }
            $0.agentClient.start = { @Sendable request in
                try await Self.startSession(for: request, id: UUID(101))
            }
        } operation: {
            Self.makeModel(workflowDirectory: workflowDirectory, database: database)
        }

        model.fork = .big
        #expect(model.isIntake)
        #expect(!model.showsComposer)  // before: intake, composer withheld

        model.bridgeAndPropose()
        await model.runTask?.value
        try await model.engine.$conversation.load()

        // After the PRD checkpoint completes and the auto-propose Session begins, the composer appears.
        #expect(!model.isGeneratingPRD)
        #expect(!model.isIntake)
        #expect(model.showsComposer)
    }

    // MARK: - Helpers

    @MainActor
    private static func makeModel(
        workflowDirectory: URL,
        database: any DatabaseWriter
    ) -> AllocateModel {
        AllocateModel(context: WorkflowContext(
            workflowID: UUID(-1), database: database,
            worktree: URL(fileURLWithPath: "/repo"),
            workflowDirectory: workflowDirectory
        ))
    }

    /// Stands in for the live client's `start`, recording the Session and its one Turn.
    private static func startSession(for request: StartRequest, id: UUID) async throws -> Session {
        try await request.database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: id, workflowID: request.workflowID, worktreePath: request.worktree.path,
                    mode: request.mode.rawValue, kind: request.kind.rawValue,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(200), sessionID: id, userPrompt: request.prompt,
                    finalAnswer: "", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        return Session(
            id: Session.ID(rawValue: id), worktree: request.worktree, mode: request.mode,
            kind: request.kind, addDirs: request.addDirs
        )
    }

    /// Stands in for the live client's `send`, appending the resumed Turn.
    private static func resumeSession(for request: SendRequest, turnID: UUID) async throws -> Session {
        try await request.database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: turnID, sessionID: request.session.id.rawValue, userPrompt: request.prompt,
                    finalAnswer: "", createdAt: fixedDate.addingTimeInterval(1), updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        return request.session
    }

    private static func eventually(
        _ condition: () -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Condition never held", sourceLocation: sourceLocation)
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("AllocateTests-\(UUID().uuidString)", isDirectory: true)
        return try openWorkflowDatabase(at: dir)
    }

    private static func makeWorkflowDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("AllocateTests-WF-\(UUID().uuidString)", isDirectory: true)
    }

    private static func artifactPath(_ workflowDirectory: URL, _ relative: String) -> String {
        workflowDirectory.appendingPathComponent(relative).path
    }

    private static func seedWorkflow(_ database: any DatabaseWriter) throws {
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: UUID(-1), repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
    }

    private static func seedCompletedPhase(
        _ database: any DatabaseWriter, kind: String, artifactPath: String, id: UUID
    ) throws {
        try database.write { db in
            try PhaseRow.insert {
                PhaseRow(
                    id: id, workflowID: UUID(-1), kind: kind, status: "complete",
                    artifactPath: artifactPath, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    /// Writes a non-empty `prd.md` at the fixed bridge path, standing in for the PRD Turn's write_artifact
    /// child. `modified` back-dates it so a subsequent rewrite's advanced modification time is observable.
    /// `nonisolated` so the off-main-actor `agentClient` stubs can call it while faking the child's write.
    nonisolated private static func writePRDFile(_ workflowDirectory: URL, modified: Date? = nil) throws {
        let url = AllocateModel.prdURL(in: workflowDirectory)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try "# PRD\n\nThe distilled requirements.".write(to: url, atomically: true, encoding: .utf8)
        if let modified {
            try FileManager.default.setAttributes([.modificationDate: modified], ofItemAtPath: url.path)
        }
    }

    private static func seedSession(_ database: any DatabaseWriter, id: UUID) throws {
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: id, workflowID: UUID(-1), worktreePath: "/repo", mode: "readOnly",
                    kind: "allocate", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    /// Seeds a big-path PRD checkpoint Turn (in the `.design` Session) and the rows the Transcript
    /// projection would write as it streams: 12 tool calls, 4 message runs and 1 thought run, so the
    /// derived counts are pin-down-able. `createdAt` is the caller's, so a post-boundary Turn can be
    /// placed for the request.
    private static func seedCheckpointTurn(
        _ database: any DatabaseWriter,
        sessionID: UUID,
        turnID: UUID,
        createdAt: Date,
        durationMs: Int?,
        cumulativeCostUSD: Double?
    ) async throws {
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: turnID, sessionID: sessionID, userPrompt: "distil the PRD",
                    durationMs: durationMs, costAmount: cumulativeCostUSD,
                    costCurrency: cumulativeCostUSD.map { _ in "USD" }, createdAt: createdAt, updatedAt: createdAt
                )
            }
            .execute(db)
            for position in 0..<12 {
                try ToolCallRow.insert {
                    ToolCallRow(
                        id: UUID(2000 + position), turnID: turnID, position: position,
                        toolCallID: "call-\(position)", title: "write_artifact", createdAt: createdAt, updatedAt: createdAt
                    )
                }
                .execute(db)
            }
            let runs = Array(repeating: MessageRunKind.message, count: 4) + [.thought]
            for (offset, kind) in runs.enumerated() {
                try MessageRunRow.insert {
                    MessageRunRow(
                        id: UUID(2100 + offset), turnID: turnID, position: 12 + offset, kind: kind.rawValue,
                        createdAt: createdAt, updatedAt: createdAt
                    )
                }
                .execute(db)
            }
        }
    }

    /// Seeds the grill's closing message — a message run in the `.design` Session carrying `text` —
    /// standing in for the verdict the grill-me Skill emits after finalizing the summary, so the
    /// recommendation parse can be driven at the model seam.
    private static func seedClosingGrillMessage(
        _ database: any DatabaseWriter, sessionID: UUID, turnID: UUID, text: String
    ) throws {
        try database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: turnID, sessionID: sessionID, userPrompt: "produce the summary",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try MessageRunRow.insert {
                MessageRunRow(
                    id: UUID(3000), turnID: turnID, position: 0, kind: MessageRunKind.message.rawValue,
                    text: text, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    /// The live grill `.design` Session the small path rediscovers and resumes.
    private static func seedDesignSession(_ database: any DatabaseWriter, id: UUID) throws {
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: id, workflowID: UUID(-1), worktreePath: "/repo", mode: "readOnly",
                    kind: "design", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func seedIssue(
        _ database: any DatabaseWriter, id: UUID, number: Int, title: String
    ) throws {
        try database.write { db in
            try IssueRow.insert {
                IssueRow(
                    id: id, workflowID: UUID(-1), number: number, title: title,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    /// Seeds `count` Issues (numbered 1…count) to stand in for the MCP child's out-of-process writes.
    private static func seedIssues(_ database: any DatabaseWriter, count: Int) async throws {
        try await database.write { db in
            for number in 1...count {
                try IssueRow.insert {
                    IssueRow(
                        id: UUID(1000 + number), workflowID: UUID(-1), number: number,
                        title: "Issue \(number)", createdAt: fixedDate, updatedAt: fixedDate
                    )
                }
                .execute(db)
            }
        }
    }
}
