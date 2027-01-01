import Clocks
import Dependencies
import Foundation
import Skills
import SQLiteData
import Store
import Testing

@testable import Agent
@testable import Chat

private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

@MainActor
@Suite("ChatEngine")
struct ChatEngineTests {

    // MARK: - Conversation rendering (shared Turn-building logic)

    // These exercise `transcriptTurns` directly — the single source of truth both the live chat and the
    // read-only transcript view build their Turns from. They operate on in-memory rows, no database,
    // since the assembly is a pure function.

    @Test
    func rowsAreGroupedIntoTheirTurnsOldestFirst() {
        let first = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "hello",
            createdAt: fixedDate, updatedAt: fixedDate
        )
        let second = TurnRow(
            id: UUID(-20), sessionID: UUID(-2), userPrompt: "more",
            createdAt: fixedDate.addingTimeInterval(1), updatedAt: fixedDate
        )
        let third = TurnRow(
            id: UUID(-30), sessionID: UUID(-2), userPrompt: "and more",
            createdAt: fixedDate.addingTimeInterval(2), updatedAt: fixedDate
        )
        let firstReply = MessageRunRow(
            id: UUID(-11), turnID: UUID(-10), position: 0, kind: "message",
            text: "Hi there", createdAt: fixedDate, updatedAt: fixedDate
        )
        let thirdReply = MessageRunRow(
            id: UUID(-31), turnID: UUID(-30), position: 1, kind: "message",
            text: "Built.", createdAt: fixedDate, updatedAt: fixedDate
        )
        let thirdCall = ToolCallRow(
            id: UUID(-32), turnID: UUID(-30), position: 0, toolCallID: "call-1", title: "Build",
            createdAt: fixedDate, updatedAt: fixedDate
        )

        // Out of order on the way in; each row lands in its own Turn, the Turns oldest first.
        #expect(
            transcriptTurns(turns: [third, first, second], messageRuns: [thirdReply, firstReply], toolCalls: [thirdCall])
                == [
                    TranscriptTurn(row: first, entries: [.reply(firstReply)]),
                    TranscriptTurn(row: second, entries: []),
                    TranscriptTurn(
                        row: third,
                        entries: [.toolCall(TranscriptToolCall(row: thirdCall, output: "")), .reply(thirdReply)]
                    ),
                ]
        )
    }

    @Test
    func thoughtsToolCallsAndRepliesInterleaveByPosition() throws {
        let turn = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "find it",
            createdAt: fixedDate, updatedAt: fixedDate
        )
        let thought = MessageRunRow(
            id: UUID(-11), turnID: UUID(-10), position: 0, kind: "thought",
            text: "Let me look.", createdAt: fixedDate, updatedAt: fixedDate
        )
        let read = ToolCallRow(
            id: UUID(-12), turnID: UUID(-10), position: 1, toolCallID: "call-1", title: "Read README.md",
            kind: "read", status: "completed",
            content: #"[{"type":"content","content":{"type":"text","text":"file contents"}}]"#,
            rawInput: #"{"path":"README.md"}"#, createdAt: fixedDate, updatedAt: fixedDate
        )
        let interim = MessageRunRow(
            id: UUID(-13), turnID: UUID(-10), position: 2, kind: "message",
            text: "Checking the tests too.", createdAt: fixedDate, updatedAt: fixedDate
        )
        let search = ToolCallRow(
            id: UUID(-14), turnID: UUID(-10), position: 3, toolCallID: "call-2", title: "Search tests",
            kind: "search", status: "completed", createdAt: fixedDate, updatedAt: fixedDate
        )
        let reply = MessageRunRow(
            id: UUID(-15), turnID: UUID(-10), position: 4, kind: "message",
            text: "Found it.", createdAt: fixedDate, updatedAt: fixedDate
        )

        let turns = transcriptTurns(
            turns: [turn], messageRuns: [reply, interim, thought], toolCalls: [search, read]
        )

        // One entry per row, in position order however the runs and calls interleave — the call carrying
        // its own output rather than a separate result row following it.
        #expect(
            turns == [
                TranscriptTurn(
                    row: turn,
                    entries: [
                        .thought(thought),
                        .toolCall(TranscriptToolCall(row: read, output: "file contents")),
                        .reply(interim),
                        .toolCall(TranscriptToolCall(row: search, output: "")),
                        .reply(reply),
                    ]
                )
            ]
        )
        #expect(try #require(turns.first).entries.map(\.id) == [0, 1, 2, 3, 4])
    }

    @Test
    func aToolCallCarriesOnlyItsTextOutput() {
        let turn = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "edit it",
            createdAt: fixedDate, updatedAt: fixedDate
        )
        // Still pending, with no input or output yet.
        let pending = ToolCallRow(
            id: UUID(-11), turnID: UUID(-10), position: 0, toolCallID: "call-1", title: "Read",
            createdAt: fixedDate, updatedAt: fixedDate
        )
        // A diff isn't rendered, so an edit with nothing else to say carries no output.
        let edit = ToolCallRow(
            id: UUID(-12), turnID: UUID(-10), position: 1, toolCallID: "call-2", title: "Edit a.swift",
            status: "completed",
            content: #"[{"type":"diff","path":"/repo/a.swift","oldText":"a","newText":"b"}]"#,
            createdAt: fixedDate, updatedAt: fixedDate
        )
        let tests = ToolCallRow(
            id: UUID(-13), turnID: UUID(-10), position: 2, toolCallID: "call-3", title: "Run tests",
            status: "failed",
            content: #"[{"type":"content","content":{"type":"text","text":"2 failures"}},{"type":"content","content":{"type":"text","text":"see log"}}]"#,
            createdAt: fixedDate, updatedAt: fixedDate
        )

        #expect(
            transcriptTurns(turns: [turn], messageRuns: [], toolCalls: [pending, edit, tests]).first?.entries == [
                .toolCall(TranscriptToolCall(row: pending, output: "")),
                .toolCall(TranscriptToolCall(row: edit, output: "")),
                .toolCall(TranscriptToolCall(row: tests, output: "2 failures\nsee log")),
            ]
        )
    }

    @Test
    func emptyMessageAndThoughtRunsAreSkipped() {
        let turn = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "hello",
            createdAt: fixedDate, updatedAt: fixedDate
        )
        let done = MessageRunRow(
            id: UUID(-13), turnID: UUID(-10), position: 2, kind: "message",
            text: "Done.", createdAt: fixedDate, updatedAt: fixedDate
        )
        let messageRuns = [
            MessageRunRow(
                id: UUID(-11), turnID: UUID(-10), position: 0, kind: "message",
                text: "", createdAt: fixedDate, updatedAt: fixedDate
            ),
            MessageRunRow(
                id: UUID(-12), turnID: UUID(-10), position: 1, kind: "thought",
                text: "", createdAt: fixedDate, updatedAt: fixedDate
            ),
            done,
        ]

        // The empty runs drop out, leaving only the real reply.
        #expect(transcriptTurns(turns: [turn], messageRuns: messageRuns, toolCalls: []).first?.entries == [.reply(done)])
    }

    @Test
    func isIntakeUntilThereAreMessages() async throws {
        let database = try Self.makeDatabase()
        let engine = Self.makeEngine(database: database)
        #expect(engine.isIntake)

        let sessionID = UUID(-2)
        try Self.seedSession(database, sessionID: sessionID)
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-10), sessionID: sessionID, userPrompt: "hello",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        try await engine.$conversation.load()

        #expect(!engine.isIntake)
    }

    @Test
    func sendHoldStopsSendButLeavesTheComposerEditable() async throws {
        let database = try Self.makeDatabase()
        let starts = LockIsolated(0)
        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                starts.withValue { $0 += 1 }
                return Session(
                    id: Session.ID(rawValue: UUID(-2)), worktree: request.worktree, mode: request.mode,
                    kind: request.kind
                )
            }
        } operation: {
            ChatEngine(
                worktree: URL(fileURLWithPath: "/repo"), mode: .readOnly, workflowID: UUID(-1),
                kind: .design, database: database
            )
        }
        engine.draftText = "hello"
        engine.sendHold = true

        #expect(engine.isSendDisabled)
        #expect(!engine.isComposerLocked)

        engine.submit()

        #expect(engine.runTask == nil)
        #expect(engine.draftText == "hello")
        #expect(starts.value == 0)

        engine.sendHold = false
        #expect(!engine.isSendDisabled)
        engine.submit()
        await engine.runTask?.value
        #expect(starts.value == 1)
    }

    // MARK: - Starting and resuming the Session

    @Test
    func firstSubmitStartsSessionWithConfiguredParameters() async throws {
        let database = try Self.makeDatabase()
        let skill = SkillResource(name: "grill-me", fileUrl: URL(fileURLWithPath: "/skills/grill-me/SKILL.md"))
        let addDirs = [URL(fileURLWithPath: "/skill")]
        let captured = LockIsolated<StartRequest?>(nil)

        let engine = withDependencies {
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
            ChatEngine(
                worktree: URL(fileURLWithPath: "/repo"), mode: .readOnly, workflowID: UUID(-1),
                kind: .design, skill: skill, addDirs: addDirs, database: database
            )
        }

        engine.draftText = "What are we building?"
        engine.submit()
        await engine.runTask?.value

        let request = try #require(captured.value)
        #expect(request.prompt == "What are we building?")
        #expect(request.mode == .readOnly)
        #expect(request.worktree == URL(fileURLWithPath: "/repo"))
        #expect(request.workflowID == UUID(-1))
        #expect(request.kind == .design)
        #expect(request.skill == skill)
        #expect(request.addDirs == addDirs)
        #expect(engine.draftText.isEmpty)
        #expect(!engine.isRunning)
        #expect(engine.errorText == nil)
    }

    @Test
    func firstSubmitSwitchesNoToolOn() async throws {
        let database = try Self.makeDatabase()
        let captured = LockIsolated<StartRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                captured.setValue(request)
                return Session(
                    id: Session.ID(rawValue: UUID(100)),
                    worktree: request.worktree, mode: request.mode, kind: request.kind
                )
            }
        } operation: {
            Self.makeEngine(database: database)
        }

        engine.draftText = "What are we building?"
        engine.submit()
        await engine.runTask?.value

        let request = try #require(captured.value)
        #expect(request.switchedOnTool == nil)
    }

    @Test
    func sendSwitchingOnAToolFlowsIntoSendRequest() async throws {
        let database = try Self.makeDatabase()
        let sessionID = UUID(-2)
        try Self.seedSession(database, sessionID: sessionID, kind: .design)
        let captured = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                return request.session
            }
        } operation: {
            Self.makeEngine(database: database, kind: .design)
        }

        // The rediscovered Session lets this resume; the switch is for this one Turn (ADR 0012).
        try await engine.send("commit the issues", origin: .user, switchingOn: .createIssue)

        #expect(captured.value?.switchedOnTool == .createIssue)
    }

    @Test
    func sendWithoutASwitchSwitchesNoToolOn() async throws {
        let database = try Self.makeDatabase()
        let sessionID = UUID(-2)
        try Self.seedSession(database, sessionID: sessionID, kind: .design)
        let captured = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                return request.session
            }
        } operation: {
            Self.makeEngine(database: database, kind: .design)
        }

        try await engine.send("follow up", origin: .user)

        let request = try #require(captured.value)
        #expect(request.switchedOnTool == nil)
    }

    @Test
    func theComposersTurnsAreUserTurns() async throws {
        let database = try Self.makeDatabase()
        let started = LockIsolated<StartRequest?>(nil)
        let sent = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                started.setValue(request)
                return Session(
                    id: Session.ID(rawValue: UUID(100)),
                    worktree: request.worktree, mode: request.mode, kind: request.kind
                )
            }
            $0.agentClient.send = { @Sendable request in
                sent.setValue(request)
                return request.session
            }
        } operation: {
            Self.makeEngine(database: database)
        }

        engine.draftText = "What are we building?"
        engine.submit()
        await engine.runTask?.value
        engine.draftText = "And then?"
        engine.submit()
        await engine.runTask?.value

        #expect(try #require(started.value).origin == .user)
        #expect(try #require(sent.value).origin == .user)
    }

    @Test
    func aHostTurnsOriginFlowsIntoStartAndSend() async throws {
        let database = try Self.makeDatabase()
        let started = LockIsolated<StartRequest?>(nil)
        let sent = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                started.setValue(request)
                return Session(
                    id: Session.ID(rawValue: UUID(100)),
                    worktree: request.worktree, mode: request.mode, kind: request.kind
                )
            }
            $0.agentClient.send = { @Sendable request in
                sent.setValue(request)
                return request.session
            }
        } operation: {
            Self.makeEngine(database: database)
        }

        try await engine.send("propose", origin: .host(label: "Propose Issues"))
        try await engine.send("commit", origin: .host(label: "Accept & Write Issues"))

        #expect(try #require(started.value).origin == .host(label: "Propose Issues"))
        #expect(try #require(sent.value).origin == .host(label: "Accept & Write Issues"))
    }

    /// The Skill is given per Turn (ADR 0013), so an engine resuming a Session another engine started —
    /// Allocate's carve resuming the grill — runs its Turn under its own Skill.
    @Test
    func aResumedTurnCarriesTheEnginesSkill() async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: .design)
        let skill = SkillResource(name: "to-issues", fileUrl: URL(fileURLWithPath: "/skills/to-issues/SKILL.md"))
        let captured = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                return request.session
            }
        } operation: {
            ChatEngine(
                worktree: URL(fileURLWithPath: "/repo"), mode: .readOnly, workflowID: UUID(-1),
                kind: .design, skill: skill, database: database
            )
        }

        try await engine.send("carve it", origin: .user)

        #expect(captured.value?.skill == skill)
    }

    @Test
    func followUpSubmitResumesSameSession() async throws {
        let database = try Self.makeDatabase()
        let startedSession = Session(
            id: Session.ID(rawValue: UUID(100)),
            worktree: URL(fileURLWithPath: "/repo"),
            mode: .readOnly,
            kind: .design
        )
        let resumed = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable _ in startedSession }
            $0.agentClient.send = { @Sendable request in
                resumed.setValue(request)
                return request.session
            }
        } operation: {
            Self.makeEngine(database: database)
        }

        engine.draftText = "first"
        engine.submit()
        await engine.runTask?.value

        engine.draftText = "second"
        engine.submit()
        await engine.runTask?.value

        let request = try #require(resumed.value)
        #expect(request.prompt == "second")
        #expect(request.session.id == startedSession.id)
    }

    @Test
    func startFailureSurfacesAsErrorText() async throws {
        let database = try Self.makeDatabase()
        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable _ in
                throw AgentError.commandNotFound(command: "no-such-agent")
            }
        } operation: {
            Self.makeEngine(database: database)
        }

        engine.draftText = "hi"
        engine.submit()
        await engine.runTask?.value

        #expect(engine.errorText != nil)
        #expect(!engine.isRunning)
    }

    @Test
    func cancelStopsInFlightTurnClearsRunningAndLeavesEngineReadyForAFreshTurn() async throws {
        let database = try Self.makeDatabase()
        let startCount = LockIsolated(0)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable request in
                startCount.withValue { $0 += 1 }
                if startCount.value == 1 {
                    // The first Turn hangs on a cancellable sleep so the engine stays running until stopped.
                    try await Task.sleep(for: .seconds(60))
                    throw CancellationError()
                }
                // A fresh Turn after cancellation starts a new Session and completes.
                return Session(
                    id: Session.ID(rawValue: UUID(100)),
                    worktree: request.worktree, mode: request.mode, kind: request.kind
                )
            }
        } operation: {
            Self.makeEngine(database: database)
        }

        engine.draftText = "first"
        engine.submit()
        #expect(engine.isRunning)

        // Cancellation clears the flag immediately, before the cancelled Turn finishes unwinding.
        engine.cancel()
        #expect(!engine.isRunning)
        await engine.runTask?.value

        // The engine accepts and runs a fresh Turn afterwards.
        engine.draftText = "second"
        engine.submit()
        await engine.runTask?.value

        #expect(!engine.isRunning)
        #expect(engine.errorText == nil)
        #expect(startCount.value == 2)
        #expect(engine.session?.id.rawValue == UUID(100))
    }

    // MARK: - Scoping and rediscovery (ADR 0005)

    @Test
    func conversationIsScopedToTheEngineKind() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(-1)
        let designSession = UUID(-2)
        let allocateSession = UUID(-3)
        try Self.seedSession(database, sessionID: designSession, workflowID: workflowID, kind: .design)
        try Self.seedSession(
            database, sessionID: allocateSession, workflowID: workflowID, kind: .allocate, seedWorkflow: false
        )
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-10), sessionID: designSession, userPrompt: "design prompt",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-20), sessionID: allocateSession, userPrompt: "allocate prompt",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let designEngine = Self.makeEngine(database: database, kind: .design)
        try await designEngine.$conversation.load()
        let allocateEngine = Self.makeEngine(database: database, kind: .allocate)
        try await allocateEngine.$conversation.load()

        // Each surface sees only its own Session's Turns — no cross-Session bleed.
        #expect(designEngine.turns.map(\.prompt) == ["design prompt"])
        #expect(allocateEngine.turns.map(\.prompt) == ["allocate prompt"])
    }

    @Test
    func sessionScopedFetchReturnsOnlyThatSessionsRowsNotASiblingOfTheSameKind() async throws {
        let database = try Self.makeDatabase()
        let workflowID = UUID(-1)
        // Two `execute` Sessions of the *same kind* for different Issues — the case the session scope
        // exists to keep apart, where the kind scope would interleave both.
        let issueOneSession = UUID(-2)
        let issueTwoSession = UUID(-3)
        try Self.seedSession(database, sessionID: issueOneSession, workflowID: workflowID, kind: .execute)
        try Self.seedSession(
            database, sessionID: issueTwoSession, workflowID: workflowID, kind: .execute, seedWorkflow: false
        )
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-10), sessionID: issueOneSession, userPrompt: "issue one",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try MessageRunRow.insert {
                MessageRunRow(
                    id: UUID(-11), turnID: UUID(-10), position: 0, kind: "message",
                    text: "issue one reply", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try ToolCallRow.insert {
                ToolCallRow(
                    id: UUID(-12), turnID: UUID(-10), position: 1, toolCallID: "call-1", title: "Build",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-20), sessionID: issueTwoSession, userPrompt: "issue two",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try MessageRunRow.insert {
                MessageRunRow(
                    id: UUID(-21), turnID: UUID(-20), position: 0, kind: "message",
                    text: "issue two reply", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try ToolCallRow.insert {
                ToolCallRow(
                    id: UUID(-22), turnID: UUID(-20), position: 1, toolCallID: "call-1", title: "Test",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let value = try await database.read { db in
            try ConversationRequest(sessionID: issueOneSession).fetch(db)
        }

        // Only Issue one's rows come back — the sibling `execute` Session does not bleed in.
        #expect(value.turns.map(\.id) == [UUID(-10)])
        #expect(value.messageRuns.map(\.text) == ["issue one reply"])
        #expect(value.toolCalls.map(\.title) == ["Build"])
        let transcript = value.transcript()
        #expect(transcript.map(\.prompt) == ["issue one"])
        #expect(transcript.flatMap(\.entries).map(\.id) == [0, 1])
    }

    @Test
    func rediscoversExistingSessionOnConstructionAndShowsHistory() async throws {
        let database = try Self.makeDatabase()
        let sessionID = UUID(-2)
        try Self.seedSession(database, sessionID: sessionID, kind: .design)
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-10), sessionID: sessionID, userPrompt: "earlier turn",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let engine = Self.makeEngine(database: database, kind: .design)
        try await engine.$conversation.load()

        // The Session is reconstituted from the row (id, pinned worktree, mode, kind) so a follow-up
        // resumes it, and reopening shows the prior history.
        #expect(engine.session?.id.rawValue == sessionID)
        #expect(engine.session?.kind == .design)
        #expect(engine.session?.worktree == URL(fileURLWithPath: "/repo"))
        #expect(engine.session?.mode == .readOnly)
        #expect(!engine.isIntake)
        #expect(engine.turns.map(\.prompt) == ["earlier turn"])
    }

    @Test
    func turnsAfterBoundaryHidesTurnsAtOrBeforeIt() async throws {
        let database = try Self.makeDatabase()
        let sessionID = UUID(-2)
        try Self.seedSession(database, sessionID: sessionID, kind: .design)
        let boundary = fixedDate.addingTimeInterval(10)
        try await database.write { db in
            // A grill Turn before the boundary and a carve Turn after it, sharing one `.design` Session
            // — the exact shape the Allocate small path filters.
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-10), sessionID: sessionID, userPrompt: "grill turn",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try MessageRunRow.insert {
                MessageRunRow(
                    id: UUID(-11), turnID: UUID(-10), position: 0, kind: "message",
                    text: "grill reply", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-20), sessionID: sessionID, userPrompt: "carve turn",
                    createdAt: boundary.addingTimeInterval(1), updatedAt: fixedDate
                )
            }
            .execute(db)
            try ToolCallRow.insert {
                ToolCallRow(
                    id: UUID(-21), turnID: UUID(-20), position: 0, toolCallID: "call-1", title: "Read design",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
            try MessageRunRow.insert {
                MessageRunRow(
                    id: UUID(-22), turnID: UUID(-20), position: 1, kind: "message",
                    text: "carve reply", createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }

        let engine = Self.makeEngine(database: database, kind: .design)
        try await engine.$conversation.load()

        // The full transcript carries both Turns…
        #expect(engine.turns.map(\.prompt) == ["grill turn", "carve turn"])
        // …but filtering to after the boundary keeps only the carve Turn, hiding the grill, and the carve
        // Turn keeps its own entries.
        let carve = engine.turns(after: boundary)
        #expect(carve.map(\.prompt) == ["carve turn"])
        #expect(carve.flatMap(\.entries).map(\.id) == [0, 1])        // A nil boundary applies no filter.
        #expect(engine.turns(after: nil).map(\.prompt) == ["grill turn", "carve turn"])
    }

    @Test
    func followUpAfterRediscoveryResumesRatherThanStarts() async throws {
        let database = try Self.makeDatabase()
        let sessionID = UUID(-2)
        try Self.seedSession(database, sessionID: sessionID, kind: .design)
        let resumed = LockIsolated<SendRequest?>(nil)
        let didStart = LockIsolated(false)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.start = { @Sendable _ in
                didStart.setValue(true)
                return Session(id: Session.ID(rawValue: UUID(99)), worktree: URL(fileURLWithPath: "/repo"), mode: .readOnly, kind: .design)
            }
            $0.agentClient.send = { @Sendable request in
                resumed.setValue(request)
                return request.session
            }
        } operation: {
            Self.makeEngine(database: database, kind: .design)
        }

        engine.draftText = "follow up"
        engine.submit()
        await engine.runTask?.value

        #expect(!didStart.value)
        #expect(resumed.value?.session.id.rawValue == sessionID)
    }

    @Test
    func noRediscoveryWhenNoSessionOfThatKindExists() async throws {
        let database = try Self.makeDatabase()
        // A Session of a *different* kind exists in the same Workflow; it must not be rediscovered.
        try Self.seedSession(database, sessionID: UUID(-2), kind: .allocate)

        let engine = Self.makeEngine(database: database, kind: .design)
        try await engine.$conversation.load()

        #expect(engine.session == nil)
        #expect(engine.isIntake)
    }

    @Test
    func rediscoversASessionCreatedAfterConstruction() async throws {
        let database = try Self.makeDatabase()
        // Built before any `.design` Session exists — the Allocate-at-window-open ordering that, when
        // rediscovery ran only once at init, left the engine stuck on `nil` and both fork buttons disabled.
        let engine = Self.makeEngine(database: database, kind: .design)
        #expect(engine.session == nil)

        // A sibling engine (the Design grill) later starts the shared `.design` Session.
        try Self.seedSession(database, sessionID: UUID(-2), kind: .design)
        try await engine.$existingSessionRow.load()

        // The engine picks it up reactively — no reconstruction — so a follow-up resumes it in place
        // rather than spuriously starting a second Session.
        #expect(engine.session?.id.rawValue == UUID(-2))
        #expect(engine.session?.kind == .design)
    }

    // MARK: - View transcript

    /// A chat host's "View transcript" button is disabled until the engine has a Session — the Design
    /// Chat before its first prompt — and opens that Session once it appears.
    @Test
    func transcriptButtonFollowsTheEnginesSession() async throws {
        let database = try Self.makeDatabase()
        let engine = Self.makeEngine(database: database, kind: .design)

        let before = TranscriptViewerButton(title: "Design", engine: engine)
        #expect(!before.isAvailable)
        #expect(before.sessionID == nil)

        try Self.seedSession(database, sessionID: UUID(-2), kind: .design)
        try await engine.$existingSessionRow.load()

        let after = TranscriptViewerButton(title: "Design", engine: engine)
        #expect(after.isAvailable)
        #expect(after.sessionID == UUID(-2))
    }

    // MARK: - Bound to one Session (Open Session)

    /// Two `execute` Sessions of the same Workflow — one per Issue, where a kind-scoped engine would
    /// interleave both — and an engine bound to the second shows only the second's Turns, message runs and
    /// tool calls.
    @Test
    func aSessionBoundEngineShowsOnlyThatSessionsConversation() async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: .execute)
        try Self.seedSession(database, sessionID: UUID(-3), kind: .execute, seedWorkflow: false)
        try await database.write { db in
            for (sessionID, turnID, label) in [(UUID(-2), UUID(-10), "issue one"), (UUID(-3), UUID(-20), "issue two")] {
                try TurnRow.insert {
                    TurnRow(
                        id: turnID, sessionID: sessionID, userPrompt: label,
                        createdAt: fixedDate, updatedAt: fixedDate
                    )
                }
                .execute(db)
                try MessageRunRow.insert {
                    MessageRunRow(
                        id: UUID(), turnID: turnID, position: 0, kind: "message",
                        text: "\(label) reply", createdAt: fixedDate, updatedAt: fixedDate
                    )
                }
                .execute(db)
                try ToolCallRow.insert {
                    ToolCallRow(
                        id: UUID(), turnID: turnID, position: 1, toolCallID: "call-1", title: "\(label) build",
                        createdAt: fixedDate, updatedAt: fixedDate
                    )
                }
                .execute(db)
            }
        }

        let engine = Self.makeBoundEngine(database: database, session: Self.session(UUID(-3), kind: .execute))
        try await engine.$conversation.load()

        #expect(engine.conversation.turns.map(\.id) == [UUID(-20)])
        #expect(engine.conversation.messageRuns.map(\.text) == ["issue two reply"])
        #expect(engine.conversation.toolCalls.map(\.title) == ["issue two build"])
        #expect(engine.turns.map(\.prompt) == ["issue two"])
        #expect(engine.turns.flatMap(\.entries).map(\.id) == [0, 1])
    }

    /// The bound Session is the engine's from construction — not the earliest of its kind, which a
    /// kind-scoped engine would rediscover — and every Turn resumes it, never starting another.
    @Test
    func aSessionBoundEngineResumesExactlyTheGivenSession() async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: .execute)
        try Self.seedSession(database, sessionID: UUID(-3), kind: .execute, seedWorkflow: false)
        let bound = Self.session(UUID(-3), kind: .execute, addDirs: [URL(fileURLWithPath: "/workflow")])
        let resumed = LockIsolated<[SendRequest]>([])

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                resumed.withValue { $0.append(request) }
                return request.session
            }
        } operation: {
            ChatEngine(session: bound, workflowID: UUID(-1), database: database)
        }

        #expect(engine.session == bound)

        engine.draftText = "you forgot to commit"
        engine.submit()
        await engine.runTask?.value
        engine.draftText = "and the tests"
        engine.submit()
        await engine.runTask?.value

        #expect(resumed.value.map(\.session) == [bound, bound])
        #expect(resumed.value.map(\.switchedOnTool) == [nil, nil])
        #expect(engine.errorText == nil)
    }

    /// `attended: true` switches `ask_user` on for a kind that is unattended by default — the request's
    /// question handler is what the Agent records the switch from — and the agent's question comes up as
    /// the card and is answered through it.
    @Test(arguments: [SessionKind.execute, .validate])
    func anAttendedOverrideSwitchesAskUserOnAndRoutesQuestionsToTheCard(kind: SessionKind) async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: kind)
        let question = Question(
            header: "Commit",
            question: "Commit the fix now?",
            options: [Question.Option(label: "Commit", description: "One commit for the fix")]
        )
        let delivered = LockIsolated<Answer?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([question])
                delivered.setValue(answer)
                return request.session
            }
        } operation: {
            ChatEngine(
                session: Self.session(UUID(-2), kind: kind), workflowID: UUID(-1), attended: true,
                database: database
            )
        }

        engine.draftText = "carry on"
        engine.submit()
        let card = try await Self.card(of: engine)
        #expect(card.questions == [question])
        card.toggle("Commit", at: 0)
        card.submit()
        await engine.runTask?.value

        #expect(engine.pendingQuestion == nil)
        #expect(delivered.value == .answered([QuestionAnswer(header: "Commit", selected: ["Commit"])]))
    }

    /// Declining through the card's Cancel answers the call as a dismissal, as in Design.
    @Test(arguments: [SessionKind.execute, .validate])
    func anAttendedOverridesQuestionIsDeclinedThroughTheCard(kind: SessionKind) async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: kind)
        let delivered = LockIsolated<Answer?>(nil)
        let clock = TestClock()

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.continuousClock = clock
            $0.agentClient.send = { @Sendable request in
                let onQuestion = try #require(request.onQuestion)
                let answer = await onQuestion([Question(header: "Go", question: "Go on?")])
                delivered.setValue(answer)
                return request.session
            }
        } operation: {
            ChatEngine(
                session: Self.session(UUID(-2), kind: kind), workflowID: UUID(-1), attended: true,
                database: database
            )
        }

        engine.draftText = "carry on"
        engine.submit()
        let card = try await Self.card(of: engine)
        card.cancel()
        await clock.advance(by: ChatEngine.declinedQuestionGrace)
        await engine.stopTask?.value
        await engine.runTask?.value

        #expect(delivered.value == .cancelled)
        #expect(engine.pendingQuestion == nil)
        #expect(engine.declinedAQuestion)
    }

    /// Without the override a bound engine takes its kind's answer, and these kinds' is unattended.
    @Test(arguments: [SessionKind.execute, .validate])
    func aSessionBoundEngineWithoutTheOverrideStaysUnattended(kind: SessionKind) async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: kind)
        let captured = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                return request.session
            }
        } operation: {
            ChatEngine(session: Self.session(UUID(-2), kind: kind), workflowID: UUID(-1), database: database)
        }

        try await engine.send("carry on", origin: .user)

        let request = try #require(captured.value)
        #expect(request.onQuestion == nil)
    }

    /// The first attended Turn after the run's unattended ones, under the run's own Skill: the agent is
    /// told `ask_user` is now on and nothing about its Skill. The preamble is built from the request the
    /// engine sends and the Session's last received Turn, just as the Agent builds it.
    @Test
    func theFirstAttendedTurnAfterAnUnattendedRunIsToldOnlyThatAskUserIsOn() async throws {
        let database = try Self.makeDatabase()
        let skill = SkillResource(
            name: "implement-issue", fileUrl: URL(fileURLWithPath: "/skills/implement-issue/SKILL.md")
        )
        try Self.seedSession(database, sessionID: UUID(-2), kind: .execute)
        try await database.write { db in
            try TurnRow.insert {
                TurnRow(
                    id: UUID(-10), sessionID: UUID(-2), userPrompt: "implement #3",
                    askUserSwitchedOn: false, skillPath: skill.fileUrl.path,
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        let captured = LockIsolated<SendRequest?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.send = { @Sendable request in
                captured.setValue(request)
                return request.session
            }
        } operation: {
            ChatEngine(
                session: Self.session(UUID(-2), kind: .execute), workflowID: UUID(-1), skill: skill,
                attended: true, database: database
            )
        }

        try await engine.send("you forgot to commit", origin: .user)

        let request = try #require(captured.value)
        let previous = try #require(try database.latestReceivedTurn(sessionID: UUID(-2)))
        let note = try #require(
            try TurnPreamble.text(
                for: TurnSetup(
                    switchedOn: request.switchedOnTool,
                    askUser: request.onQuestion != nil,
                    skill: request.skill?.fileUrl
                ),
                after: TurnSetup(previous)
            )
        )
        #expect(note.contains("`ask_user` is now switched on"))
        #expect(!note.contains("Skill"))
    }

    @Test
    func aSessionBoundEngineReadsBusyForItsSession() async throws {
        let database = try Self.makeDatabase()
        try Self.seedSession(database, sessionID: UUID(-2), kind: .validate)
        let subscriber = LockIsolated<AsyncStream<Set<Session.ID>>.Continuation?>(nil)

        let engine = withDependencies {
            $0.defaultDatabase = database
            $0.agentClient.busySessions = {
                let (stream, continuation) = AsyncStream<Set<Session.ID>>.makeStream()
                subscriber.setValue(continuation)
                return stream
            }
        } operation: {
            ChatEngine(
                session: Self.session(UUID(-2), kind: .validate), workflowID: UUID(-1), attended: true,
                database: database
            )
        }
        try await Self.eventually { subscriber.value != nil }

        // A sibling Session's Turn doesn't lock this one.
        subscriber.value?.yield([Session.ID(rawValue: UUID(-3))])
        try await Task.sleep(for: .milliseconds(20))
        #expect(!engine.isSessionBusy)

        subscriber.value?.yield([Session.ID(rawValue: UUID(-2))])
        try await Self.eventually { engine.isSessionBusy }
        #expect(engine.isComposerLocked)

        subscriber.value?.yield([])
        try await Self.eventually { !engine.isSessionBusy }
        #expect(!engine.isComposerLocked)
        subscriber.value?.finish()
    }

    // MARK: - Helpers

    private static func session(_ id: UUID, kind: SessionKind, addDirs: [URL] = []) -> Session {
        Session(
            id: Session.ID(rawValue: id), worktree: URL(fileURLWithPath: "/repo"), mode: .readOnly, kind: kind,
            addDirs: addDirs
        )
    }

    private static func makeBoundEngine(database: any DatabaseWriter, session: Session) -> ChatEngine {
        withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ChatEngine(session: session, workflowID: UUID(-1), database: database)
        }
    }

    private static func card(of engine: ChatEngine) async throws -> PendingQuestion {
        try await eventually { engine.pendingQuestion != nil }
        return try #require(engine.pendingQuestion)
    }

    private static func eventually(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if condition() { return }
            try await Task.sleep(for: .milliseconds(2))
        }
        Issue.record("Condition never held")
    }

    private static func makeEngine(
        database: any DatabaseWriter,
        kind: SessionKind = .design
    ) -> ChatEngine {
        withDependencies {
            $0.defaultDatabase = database
        } operation: {
            ChatEngine(
                worktree: URL(fileURLWithPath: "/repo"), mode: .readOnly, workflowID: UUID(-1),
                kind: kind, database: database
            )
        }
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ChatTests-\(UUID().uuidString)", isDirectory: true)
        return try openWorkflowDatabase(at: dir)
    }

    private static func seedWorkflow(
        _ database: any DatabaseWriter,
        workflowID: UUID = UUID(-1)
    ) throws {
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(
                    id: workflowID, repoPath: "/repo",
                    createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }

    private static func seedSession(
        _ database: any DatabaseWriter,
        sessionID: UUID,
        workflowID: UUID = UUID(-1),
        kind: SessionKind = .design,
        seedWorkflow: Bool = true
    ) throws {
        if seedWorkflow {
            try Self.seedWorkflow(database, workflowID: workflowID)
        }
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/repo", mode: "readOnly",
                    kind: kind.rawValue, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
    }
}
