import Agent
import Dependencies
import Foundation
import Skills
import SQLiteData
import Store
import Testing
import Worktree

@testable import Design

private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

@MainActor
@Suite("DesignModel")
struct DesignModelTests {

    // MARK: - Engine wiring

    @Test
    func firstSubmitStartsReadOnlySessionUnderSkill() async throws {
        let database = try Self.makeDatabase()
        // The Skill is loaded from the Skills bundle at init, not injected.
        let skill = loadSkill(.grillMe)
        let captured = LockIsolated<StartRequest?>(nil)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                captured.setValue(request)
                return Session(
                    id: Session.ID(rawValue: UUID(100)),
                    worktree: request.worktree,
                    mode: request.mode,
                    kind: request.kind,
                    addDirs: request.addDirs
                )
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: Self.makeWorkflowDirectory()
            ))
        }

        model.engine.draftText = "What are we building?"
        model.engine.submit()
        await model.engine.runTask?.value

        let request = try #require(captured.value)
        #expect(request.mode == .readOnly)
        #expect(request.worktree == URL(fileURLWithPath: "/repo"))
        #expect(request.workflowID == UUID(-1))
        #expect(request.skill == skill)
    }

    // MARK: - Generating the design summary

    @Test
    func generateSummaryIsUnavailableUntilSessionStarts() async throws {
        let database = try Self.makeDatabase()
        let model = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                Session(id: Session.ID(rawValue: UUID(100)), worktree: request.worktree, mode: request.mode, kind: request.kind)
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: Self.makeWorkflowDirectory()
            ))
        }
        #expect(!model.isGenerateSummaryAvailable)

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value

        #expect(model.isGenerateSummaryAvailable)
    }

    @Test
    func generateSummaryWritesArtifactAndCompletesPhase() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let sessionID = UUID(100)
        try Self.seedSession(database, sessionID: sessionID)
        let turns = LockIsolated(0)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                Session(id: Session.ID(rawValue: sessionID), worktree: request.worktree, mode: request.mode, kind: request.kind)
            }
            $0.agentClient.send = { @Sendable request in
                // Each Turn needs a distinct id; the Session is rediscovered, so the kick-off and the
                // finalization both resume it (two sends).
                let n = turns.withValue { value -> Int in defer { value += 1 }; return value }
                // Simulate the write_artifact tool: only the finalization Turn switches the writer on, so
                // only it persists the file; the kick-off Turn does not.
                if let path = request.switchedOnTool?.artifactURL?.path {
                    try Self.writeArtifactFile("# Design\n\nThe plan.", toPath: path)
                }
                try await request.database.write { db in
                    try TurnRow.insert {
                        TurnRow(
                            id: UUID(200 + n), sessionID: sessionID, userPrompt: request.prompt,
                            finalAnswer: "done",
                            createdAt: fixedDate.addingTimeInterval(TimeInterval(n)), updatedAt: fixedDate
                        )
                    }
                    .execute(db)
                }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: workflowDirectory
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value

        model.generateSummary()
        await model.runTask?.value
        try await model.$designPhase.load()

        let summaryURL = workflowDirectory
            .appending(path: "phases/design", directoryHint: .isDirectory)
            .appending(path: "summary.md")
        #expect(model.summarySavedURL == summaryURL)
        #expect(try String(contentsOf: summaryURL, encoding: .utf8) == "# Design\n\nThe plan.")
        #expect(model.engine.errorText == nil)
        #expect(!model.engine.isRunning)

        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("design") }.fetchOne(db)
        }
        #expect(phase?.workflowID == UUID(-1))
        #expect(phase?.status == "complete")
        #expect(phase?.artifactPath == summaryURL.path)
    }

    /// ADR 0012: the summary Turn switches `write_artifact` on, carrying the summary's path; a grill Turn
    /// switches nothing on.
    @Test
    func onlyTheSummaryTurnSwitchesOnWriteArtifact() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let sessionID = UUID(100)
        try Self.seedSession(database, sessionID: sessionID)
        let switches = LockIsolated<[TurnTool?]>([])

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                switches.withValue { $0.append(request.switchedOnTool) }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: workflowDirectory
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value
        model.generateSummary()
        await model.runTask?.value

        let summaryURL = workflowDirectory
            .appending(path: "phases/design", directoryHint: .isDirectory)
            .appending(path: "summary.md")
        #expect(switches.value == [nil, .writeArtifact(summaryURL)])
    }

    /// A grill Turn is typed; the summary Turn is sent from a button, under its label.
    @Test
    func theSummaryTurnIsAHostTurnUnderItsLabel() async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(100))
        let origins = LockIsolated<[TurnOrigin]>([])

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                origins.withValue { $0.append(request.origin) }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: Self.makeWorkflowDirectory()
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value
        model.generateSummary()
        await model.runTask?.value

        #expect(origins.value == [.user, .host(label: "Generate Design Summary")])
    }

    /// ADR 0012: the user is watching every Design Turn — a grill Turn and the summary alike — so each
    /// offers an answer, which switches `ask_user` on for it.
    @Test
    func everyDesignTurnSwitchesAskUserOn() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        try Self.seedSession(database, sessionID: UUID(100))
        let asksUser = LockIsolated<[Bool]>([])

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                asksUser.withValue { $0.append(request.onQuestion != nil) }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: workflowDirectory
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value
        model.generateSummary()
        await model.runTask?.value

        #expect(asksUser.value == [true, true])
    }

    @Test
    func reRunningSummaryOverwritesFileAndUpdatesSamePhaseRow() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let sessionID = UUID(100)
        try Self.seedSession(database, sessionID: sessionID)
        let calls = LockIsolated(0)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                Session(id: Session.ID(rawValue: sessionID), worktree: request.worktree, mode: request.mode, kind: request.kind)
            }
            $0.agentClient.send = { @Sendable request in
                let n = calls.withValue { value -> Int in
                    defer { value += 1 }
                    return value
                }
                // Both finalization Turns switch the writer on and overwrite the same file with fresh
                // content; the kick-off Turn (writer off) leaves it alone.
                if let path = request.switchedOnTool?.artifactURL?.path {
                    try Self.writeArtifactFile(n == 1 ? "# First" : "# Second", toPath: path)
                }
                try await request.database.write { db in
                    try TurnRow.insert {
                        TurnRow(
                            id: UUID(200 + n), sessionID: sessionID, userPrompt: request.prompt,
                            finalAnswer: "done",
                            createdAt: fixedDate.addingTimeInterval(TimeInterval(n)), updatedAt: fixedDate
                        )
                    }
                    .execute(db)
                }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: workflowDirectory
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value

        model.generateSummary()
        await model.runTask?.value
        model.generateSummary()
        await model.runTask?.value
        try await model.$designPhase.load()

        let summaryURL = workflowDirectory
            .appending(path: "phases/design", directoryHint: .isDirectory)
            .appending(path: "summary.md")
        #expect(try String(contentsOf: summaryURL, encoding: .utf8) == "# Second")
        #expect(model.summarySavedURL == summaryURL)

        let designPhases = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("design") }.fetchAll(db)
        }
        #expect(designPhases.count == 1)
        #expect(designPhases.first?.status == "complete")
        #expect(designPhases.first?.artifactPath == summaryURL.path)
    }

    @Test
    func generateSummaryDoesNotCompletePhaseWhenNothingWritten() async throws {
        let database = try Self.makeDatabase()
        let workflowDirectory = Self.makeWorkflowDirectory()
        let sessionID = UUID(100)
        try Self.seedSession(database, sessionID: sessionID)
        let turns = LockIsolated(0)

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.start = { @Sendable request in
                Session(id: Session.ID(rawValue: sessionID), worktree: request.worktree, mode: request.mode, kind: request.kind)
            }
            $0.agentClient.send = { @Sendable request in
                // The finalization Turn returns without ever calling write_artifact — no file appears.
                let n = turns.withValue { value -> Int in defer { value += 1 }; return value }
                try await request.database.write { db in
                    try TurnRow.insert {
                        TurnRow(
                            id: UUID(200 + n), sessionID: sessionID, userPrompt: request.prompt,
                            finalAnswer: "I forgot to save.",
                            createdAt: fixedDate.addingTimeInterval(TimeInterval(n)), updatedAt: fixedDate
                        )
                    }
                    .execute(db)
                }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: workflowDirectory
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value

        model.generateSummary()
        await model.runTask?.value

        // No file was written, the Phase is not completed, and an error is surfaced.
        let summaryURL = workflowDirectory
            .appending(path: "phases/design", directoryHint: .isDirectory)
            .appending(path: "summary.md")
        #expect(!FileManager.default.fileExists(atPath: summaryURL.path))
        #expect(model.summarySavedURL == nil)
        #expect(model.engine.errorText != nil)
        #expect(!model.engine.isRunning)

        let phase = try await database.read { db in
            try PhaseRow.where { $0.kind.eq("design") }.fetchOne(db)
        }
        #expect(phase == nil)
    }

    @Test
    func savedSummaryBannerSurvivesRelaunch() async throws {
        // Simulates reopening the app: the model is constructed fresh against a database that already
        // holds a completed design Phase. The saved-summary confirmation must come back from the row,
        // not depend on an in-memory flag set during this session.
        let database = try Self.makeDatabase()
        let summaryPath = "/wf/phases/design/summary.md"
        try Self.seedCompletedDesignPhase(database, summaryPath: summaryPath)

        let model = withDependencies {
            $0.defaultDatabase = database
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: Self.makeWorkflowDirectory()
            ))
        }
        try await model.$designPhase.load()

        #expect(model.summarySavedURL == URL(fileURLWithPath: summaryPath))
    }

    @Test
    func savedSummaryBannerSurvivesAFollowUpTurn() async throws {
        // The banner reads the completed Phase row alone, so a follow-up message sent after the summary
        // was saved leaves it up.
        let database = try Self.makeDatabase()
        let summaryPath = "/wf/phases/design/summary.md"
        try Self.seedCompletedDesignPhase(database, summaryPath: summaryPath)
        let turns = LockIsolated(0)

        let model = withDependencies {
            $0.defaultDatabase = database
            // No Session yet, so the follow-up starts one.
            $0.agentClient.start = { @Sendable request in
                turns.withValue { $0 += 1 }
                return Session(id: Session.ID(rawValue: UUID(100)), worktree: request.worktree, mode: request.mode, kind: request.kind)
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: Self.makeWorkflowDirectory()
            ))
        }
        try await model.$designPhase.load()

        model.engine.draftText = "One more thing"
        model.engine.submit()
        await model.engine.runTask?.value
        try await model.$designPhase.load()

        #expect(turns.value == 1)
        #expect(model.engine.errorText == nil)
        #expect(model.summarySavedURL == URL(fileURLWithPath: summaryPath))
    }

    // MARK: - Suggesting a Workflow name

    private static let namingClosingMessage = """
        A contained change — carve it straight from here.

        <!-- workflow_title: PR branch names -->
        <!-- workflow_slug: PR Branch Names -->
        <!-- prd_recommended: false -->
        """

    @Test
    func generateSummarySuggestsTheNameFromItsClosingMessage() async throws {
        let model = try await Self.generateSummary(
            closingMessage: Self.namingClosingMessage,
            workflow: WorkflowRow(id: UUID(-1), title: "", createdAt: fixedDate, updatedAt: fixedDate)
        )

        #expect(model.nameSuggestion == WorkflowNameSuggestion(title: "PR branch names", slug: "pr-branch-names"))

        model.dismissNameSuggestion()
        #expect(model.nameSuggestion == nil)
    }

    @Test
    func aSummaryWithoutSentinelsSuggestsItsHeading() async throws {
        let model = try await Self.generateSummary(
            closingMessage: "done",
            workflow: WorkflowRow(id: UUID(-1), createdAt: fixedDate, updatedAt: fixedDate)
        )

        #expect(model.nameSuggestion == WorkflowNameSuggestion(title: "Design", slug: "design"))
    }

    @Test
    func noSuggestionWhenItIsAlreadyTheStoredName() async throws {
        let model = try await Self.generateSummary(
            closingMessage: Self.namingClosingMessage,
            workflow: WorkflowRow(
                id: UUID(-1), title: "PR branch names", slug: "pr-branch-names",
                createdAt: fixedDate, updatedAt: fixedDate
            )
        )

        #expect(model.nameSuggestion == nil)
    }

    @Test
    func aSuggestionDifferingOnlyInSlugIsOffered() async throws {
        let model = try await Self.generateSummary(
            closingMessage: Self.namingClosingMessage,
            workflow: WorkflowRow(
                id: UUID(-1), title: "PR branch names", slug: "branches",
                createdAt: fixedDate, updatedAt: fixedDate
            )
        )

        #expect(model.nameSuggestion?.slug == "pr-branch-names")
    }

    @Test
    func onceThePushLocksTheSlugOnlyTheTitleHasToMatch() async throws {
        let matching = try await Self.generateSummary(
            closingMessage: Self.namingClosingMessage,
            workflow: WorkflowRow(
                id: UUID(-1), title: "PR branch names", slug: "", pushedCommit: "abc123",
                createdAt: fixedDate, updatedAt: fixedDate
            )
        )
        #expect(matching.nameSuggestion == nil)

        let renamed = try await Self.generateSummary(
            closingMessage: Self.namingClosingMessage,
            workflow: WorkflowRow(
                id: UUID(-1), title: "Old name", slug: "", pushedCommit: "abc123",
                createdAt: fixedDate, updatedAt: fixedDate
            )
        )
        #expect(renamed.nameSuggestion?.title == "PR branch names")
    }

    @Test
    func aFailedSummaryTurnSuggestsNothing() async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(100))

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            // The Turn names the Workflow but never saves the summary.
            $0.agentClient.send = { @Sendable request in
                try await Self.insertTurn(request, finalAnswer: Self.namingClosingMessage)
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: Self.makeWorkflowDirectory()
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value
        model.generateSummary()
        await model.runTask?.value

        #expect(model.engine.errorText != nil)
        #expect(model.nameSuggestion == nil)
    }

    /// Runs a kick-off Turn and then the summary Turn against a Workflow stored as `workflow`, the summary
    /// Turn saving `# Design` and closing with `closingMessage`.
    private static func generateSummary(closingMessage: String, workflow: WorkflowRow) async throws -> DesignModel {
        let database = try makeDatabase()
        try await database.write { db in
            try WorkflowRow.insert { workflow }.execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(100), workflowID: workflow.id, worktreePath: "/repo", mode: "readOnly",
                    kind: "design", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let model = withDependencies {
            $0.defaultDatabase = database
            $0.uuid = .incrementing
            $0.date.now = fixedDate
            $0.agentClient.send = { @Sendable request in
                if let path = request.switchedOnTool?.artifactURL?.path {
                    try writeArtifactFile("# Design\n\nThe plan.", toPath: path)
                    try await insertTurn(request, finalAnswer: closingMessage)
                } else {
                    try await insertTurn(request, finalAnswer: "Press Generate Design Summary.")
                }
                return request.session
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: workflow.id, database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: makeWorkflowDirectory()
            ))
        }

        model.engine.draftText = "kick off"
        model.engine.submit()
        await model.engine.runTask?.value
        model.generateSummary()
        await model.runTask?.value
        #expect(model.engine.errorText == nil)
        return model
    }

    /// Records a Turn of the request's Session ending in `finalAnswer`, later than any recorded before it.
    nonisolated private static func insertTurn(_ request: SendRequest, finalAnswer: String) async throws {
        try await request.database.write { db in
            let count = try TurnRow.fetchCount(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(200 + count), sessionID: request.session.id.rawValue, userPrompt: request.prompt,
                    finalAnswer: finalAnswer,
                    createdAt: fixedDate.addingTimeInterval(TimeInterval(count)), updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    // MARK: - Stale-worktree banner

    @Test
    func aLaggingWorktreeShowsTheBannerAndHoldsSend() async throws {
        let lag = BaseLag(base: "main", behind: 3)
        let model = try Self.makeModel { _ in lag }

        await model.checkBaseFreshness()

        #expect(model.baseFreshness == .behind(lag))
        #expect(model.engine.sendHold)
        model.engine.draftText = "kick off"
        #expect(model.engine.isSendDisabled)
        #expect(!model.engine.isComposerLocked)
    }

    @Test
    func anUpToDateWorktreeShowsNothing() async throws {
        let model = try Self.makeModel { _ in nil }

        await model.checkBaseFreshness()

        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
    }

    @Test
    func aFailedCheckShowsNothing() async throws {
        struct FetchFailed: Error {}
        let model = try Self.makeModel { _ in throw FetchFailed() }

        await model.checkBaseFreshness()

        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
    }

    @Test
    func dismissHidesTheBannerAndReleasesSend() async throws {
        let model = try Self.makeModel { _ in BaseLag(base: "main", behind: 1) }
        await model.checkBaseFreshness()

        model.dismissBaseFreshness()

        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
        model.engine.draftText = "kick off"
        #expect(!model.engine.isSendDisabled)
    }

    @Test
    func aTurnSentBeforeTheCheckResolvesMeansNoBanner() async throws {
        let entered = LockIsolated(false)
        let release = DispatchSemaphore(value: 0)
        let model = try Self.makeModel { _ in
            entered.setValue(true)
            release.wait()
            return BaseLag(base: "main", behind: 2)
        }

        let check = Task { await model.checkBaseFreshness() }
        while !entered.value {
            try await Task.sleep(for: .milliseconds(2))
        }
        // The check in flight holds nothing.
        model.engine.draftText = "kick off"
        #expect(!model.engine.isSendDisabled)
        model.engine.submit()
        await model.engine.runTask?.value
        release.signal()
        await check.value

        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
    }

    @Test
    func noCheckRunsOutsideIntake() async throws {
        let database = try Self.makeDatabase()
        let sessionID = UUID(100)
        try Self.seedSession(database, sessionID: sessionID)
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(200), sessionID: sessionID, userPrompt: "kick off",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        let checks = LockIsolated(0)
        let model = try Self.makeModel(database: database) { _ in
            checks.withValue { $0 += 1 }
            return BaseLag(base: "main", behind: 2)
        }
        try #require(!model.isIntake)

        await model.checkBaseFreshness()

        #expect(checks.value == 0)
        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
    }

    @Test
    func updateFastForwardsThenHidesTheBannerAndReleasesSend() async throws {
        let fastForwarded = LockIsolated<[URL]>([])
        let model = try Self.makeModel { _ in
            BaseLag(base: "main", behind: 3)
        } fastForwardToBase: { worktree in
            fastForwarded.withValue { $0.append(worktree) }
        }
        await model.checkBaseFreshness()

        await model.updateToBase()

        #expect(fastForwarded.value == [URL(fileURLWithPath: "/repo")])
        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
        model.engine.draftText = "kick off"
        #expect(!model.engine.isSendDisabled)
    }

    @Test
    func anUpdateInFlightHoldsSendAndCantBeDismissed() async throws {
        let lag = BaseLag(base: "main", behind: 3)
        let entered = LockIsolated(false)
        let release = DispatchSemaphore(value: 0)
        let model = try Self.makeModel { _ in
            lag
        } fastForwardToBase: { _ in
            entered.setValue(true)
            release.wait()
        }
        await model.checkBaseFreshness()

        let update = Task { await model.updateToBase() }
        while !entered.value {
            try await Task.sleep(for: .milliseconds(2))
        }
        #expect(model.baseFreshness == .updating(lag))
        model.engine.draftText = "kick off"
        #expect(model.engine.isSendDisabled)
        #expect(!model.engine.isComposerLocked)
        model.dismissBaseFreshness()
        #expect(model.baseFreshness == .updating(lag))
        release.signal()
        await update.value

        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
    }

    @Test
    func aFailedUpdateShowsGitsErrorAndKeepsSendHeld() async throws {
        let lag = BaseLag(base: "main", behind: 3)
        let model = try Self.makeModel { _ in
            lag
        } fastForwardToBase: { _ in
            throw FastForwardFailed()
        }
        await model.checkBaseFreshness()

        await model.updateToBase()

        #expect(model.baseFreshness == .failed(lag, message: FastForwardFailed.message))
        #expect(model.engine.sendHold)
        model.engine.draftText = "kick off"
        #expect(model.engine.isSendDisabled)
    }

    @Test
    func updateRetriesAfterAFailure() async throws {
        let attempts = LockIsolated(0)
        let model = try Self.makeModel { _ in
            BaseLag(base: "main", behind: 3)
        } fastForwardToBase: { _ in
            let attempt = attempts.withValue { $0 += 1; return $0 }
            if attempt == 1 { throw FastForwardFailed() }
        }
        await model.checkBaseFreshness()
        await model.updateToBase()

        await model.updateToBase()

        #expect(attempts.value == 2)
        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
    }

    @Test
    func dismissAfterAFailedUpdateHidesTheBannerAndReleasesSend() async throws {
        let model = try Self.makeModel { _ in
            BaseLag(base: "main", behind: 3)
        } fastForwardToBase: { _ in
            throw FastForwardFailed()
        }
        await model.checkBaseFreshness()
        await model.updateToBase()

        model.dismissBaseFreshness()

        #expect(model.baseFreshness == .hidden)
        #expect(!model.engine.sendHold)
        model.engine.draftText = "kick off"
        #expect(!model.engine.isSendDisabled)
    }

    private struct FastForwardFailed: LocalizedError {
        static let message = "fatal: Not possible to fast-forward, aborting."
        var errorDescription: String? { Self.message }
    }

    /// A Design model on a fresh Workflow whose `baseLag` and `fastForwardToBase` are the given stubs, and
    /// whose first send starts a Session.
    private static func makeModel(
        database: (any DatabaseWriter)? = nil,
        baseLag: @escaping @Sendable (URL) throws -> BaseLag?,
        fastForwardToBase: @escaping @Sendable (URL) throws -> Void = { _ in }
    ) throws -> DesignModel {
        let database = try database ?? makeDatabase()
        return withDependencies {
            $0.defaultDatabase = database
            $0.worktreeClient.baseLag = baseLag
            $0.worktreeClient.fastForwardToBase = fastForwardToBase
            $0.agentClient.start = { @Sendable request in
                Session(id: Session.ID(rawValue: UUID(100)), worktree: request.worktree, mode: request.mode, kind: request.kind)
            }
        } operation: {
            DesignModel(context: WorkflowContext(
                workflowID: UUID(-1), database: database,
                worktree: URL(fileURLWithPath: "/repo"),
                workflowDirectory: makeWorkflowDirectory()
            ))
        }
    }

    // MARK: - Helpers

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("DesignTests-\(UUID().uuidString)", isDirectory: true)
        return try openWorkflowDatabase(at: dir)
    }

    private static func makeWorkflowDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("DesignTests-WF-\(UUID().uuidString)", isDirectory: true)
    }

    /// Stands in for the write_artifact MCP child: create intermediate directories and write the file.
    /// `nonisolated` so the `@Sendable` agent-client closures can call it off the main actor.
    nonisolated private static func writeArtifactFile(_ markdown: String, toPath path: String) throws {
        let url = URL(fileURLWithPath: path)
        try FileManager.default.createDirectory(
            at: url.deletingLastPathComponent(), withIntermediateDirectories: true
        )
        try markdown.write(to: url, atomically: true, encoding: .utf8)
    }

    private static func seedCompletedDesignPhase(
        _ database: any DatabaseWriter, summaryPath: String
    ) throws {
        let workflowID = UUID(-1)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
            try PhaseRow.insert {
                PhaseRow(
                    id: UUID(-2), workflowID: workflowID, kind: "design", status: "complete",
                    artifactPath: summaryPath, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func seedSession(_ database: any DatabaseWriter, sessionID: UUID) throws {
        let workflowID = UUID(-1)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/repo", mode: "readOnly",
                    kind: "design", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }
}
