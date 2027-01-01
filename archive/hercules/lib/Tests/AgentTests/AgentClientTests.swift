import ACP
import Clocks
import Dependencies
import DependenciesTestSupport
import Foundation
import Skills
import SQLiteData
import Store
import Testing

@testable import Agent

/// The connection manager against the fake ACP agent over real stdio: one agent process per Session,
/// one `session/prompt` per Turn, projected into a real Workflow database.
@Suite(
    "AgentClient — fake agent over stdio",
    .timeLimit(.minutes(1)),
    .dependency(\.uuid, .incrementing),
    .dependency(\.date, .constant(Date(timeIntervalSinceReferenceDate: 1_234_567_890))),
    // Never advanced, so no Chat goes idle and no stopped Turn's grace runs out unless a test says so.
    .dependency(\.continuousClock, TestClock())
)
struct AgentClientTests {
    // MARK: Turns

    @Test func aTwoTurnSessionRunsBothTurnsOnOneProcess() async throws {
        // One handshake and one `session/new`, then both prompts: a second process would expect its
        // own handshake, and fail the follow-up.
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Hi"),
            FakeAgent.endTurn(),
            FakeAgent.expectPrompt("follow up"),
            FakeAgent.messageChunk("Again"),
            FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            let resumed = try await client.send(sendRequest(prompt: "follow up", session: session, database: database))
            #expect(resumed.id == session.id)
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.userPrompt) == ["follow up", "hello"])
        #expect(turns.map(\.finalAnswer) == ["Again", "Hi"])
        #expect(turns.allSatisfy { !$0.isError })
    }

    @Test func eachTurnRecordsWhoAuthoredItsPrompt() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.endTurn(),
            FakeAgent.expectPrompt("distil the PRD"),
            FakeAgent.endTurn(),
            FakeAgent.expectPrompt("follow up"),
            FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(
                startRequest(prompt: "hello", origin: .host(label: "Propose Issues"), database: database, workflowID: workflowID)
            )
            _ = try await client.send(
                sendRequest(prompt: "distil the PRD", origin: .host(label: "Generate PRD"), session: session, database: database)
            )
            _ = try await client.send(sendRequest(prompt: "follow up", session: session, database: database))
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.userPrompt) == ["distil the PRD", "follow up", "hello"])
        #expect(turns.map(\.originValue) == [.host(label: "Generate PRD"), .user, .host(label: "Propose Issues")])
    }

    @Test func theSessionRowRecordsTheAgentsSessionAndTheProfile() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        let session = try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
        }
        await client.closeSession(session.id)

        let row = try #require(try await database.read { db in try SessionRow.fetchOne(db) })
        #expect(row.id == session.id.rawValue)
        #expect(row.agentSessionID == FakeAgent.sessionID)
        #expect(row.agentProfileID == profile.id)
        #expect(row.mode == AgentMode.write.rawValue)
    }

    /// ADR 0012, ADR 0014: Hercules's one tools server is attached to every Session at `session/new` —
    /// an unattended one too — pointed at the Workflow database, this Session and its own question
    /// channel. A Validate Session's tools server serves `propose_issue` and `submit_review` too.
    @Test func everySessionIsOpenedWithHerculesToolsAttached() async throws {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID(uuidString: "00000000-0000-0000-0000-00000000000A")!
        let profile = try FakeAgent.profile(FakeAgent.opening(newSessionParams: [
            "mcpServers": [
                [
                    "name": "hercules",
                    "command": .string(HerculesMCP.serverCommand),
                    "args": [
                        "--mcp-server", "--validate",
                        "--db", .string(database.path),
                        "--workflow-id", .string(workflowID.uuidString),
                        "--session-id", .string(sessionID.uuidString),
                        "--question-channel",
                        .string(QuestionChannel.directory(forSession: Session.ID(rawValue: sessionID)).path),
                    ],
                ],
            ],
        ]) + [FakeAgent.expectPrompt("review", preamble: true), FakeAgent.endTurn()])
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.validate: .init(profile: profile.id)])) {
            _ = try await client.start(startRequest(
                prompt: "review", mode: .readOnly, kind: .validate, sessionID: sessionID,
                database: database, workflowID: workflowID
            ))
        }
    }

    /// A Turn's row carries the tool its request switches on, and only that Turn's does (ADR 0012).
    @Test func aTurnsRowSwitchesOnTheToolItsRequestNames() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("commit", preamble: true), FakeAgent.endTurn(),
            // Led by a note that `create_issue` is off again.
            FakeAgent.expectPrompt("follow up", preamble: true), FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.allocate: .init(profile: profile.id)])) {
            let session = try await client.start(StartRequest(
                prompt: "commit", worktree: FileManager.default.temporaryDirectory, mode: .readOnly,
                database: database, workflowID: workflowID, kind: .allocate, switchedOnTool: .createIssue,
                onQuestion: Self.answering
            ))
            _ = try await client.send(sendRequest(prompt: "follow up", session: session, database: database))
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.userPrompt) == ["commit", "follow up"])
        #expect(turns.map(\.switchedOn) == [.createIssue, nil])
        // Both Turns have finished, so nothing is switched on any more.
        #expect(try database.switchedOnTool(sessionID: turns[0].sessionID) == nil)
    }

    /// A Turn with someone to answer switches `ask_user` on for itself alone; one without leaves it off
    /// (ADR 0012).
    @Test func aTurnsRowSwitchesAskUserOnOnlyWhenItHasSomeoneToAnswer() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("attended", preamble: true), FakeAgent.endTurn(),
            // Led by a note that `ask_user` is off again.
            FakeAgent.expectPrompt("unattended", preamble: true), FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(StartRequest(
                prompt: "attended", worktree: FileManager.default.temporaryDirectory, mode: .write,
                database: database, workflowID: workflowID, kind: .design, onQuestion: { _ in .cancelled }
            ))
            _ = try await client.send(SendRequest(prompt: "unattended", session: session, database: database))
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.userPrompt) == ["attended", "unattended"])
        #expect(turns.map(\.askUserSwitchedOn) == [true, false])
        // Both Turns have finished, so `ask_user` is off again.
        #expect(try database.isAskUserSwitchedOn(sessionID: turns[0].sessionID) == false)
    }

    /// The Agent's half of the round trip: while an attended Turn runs, a call announced on the Session's
    /// channel — as the asker the agent started would announce it — is put to the Turn's handler, and
    /// the handler's answer comes back to the call.
    @Test func anAttendedTurnsQuestionIsAnsweredThroughTheSessionsChannel() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            ["expectNotification": ["method": "session/cancel"]],
            FakeAgent.endTurn("cancelled"),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        let sessionID = UUID()
        let channel = QuestionChannel.directory(forSession: Session.ID(rawValue: sessionID))
        defer { try? FileManager.default.removeItem(at: channel) }
        let storage = Question(header: "Storage", question: "SQLite or a file?")
        let asked = LockIsolated<[[Question]]>([])

        let turn = Task {
            try await withConfig(config) {
                try await client.start(StartRequest(
                    prompt: "hello", worktree: FileManager.default.temporaryDirectory, mode: .write,
                    database: database, workflowID: workflowID, kind: .design, sessionID: sessionID,
                    onQuestion: { questions in
                        asked.withValue { $0.append(questions) }
                        return .answered([QuestionAnswer(header: "Storage", selected: ["SQLite"])])
                    }
                ))
            }
        }
        try await eventually { try database.read { db in try TurnRow.fetchCount(db) } == 1 }

        let answer = try await QuestionAsker(channelDirectory: channel).ask(callID: "toolu_01", questions: [storage])

        #expect(answer == .answered([QuestionAnswer(header: "Storage", selected: ["SQLite"])]))
        #expect(asked.value == [[storage]])
        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }
    }

    /// A call an earlier agent process announced and never retracted — its server was killed with it —
    /// is cleared when the Session gets a fresh process, rather than coming up as a question nobody asks.
    @Test func aFreshProcessClearsTheSessionsChannel() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()
        let channel = QuestionChannel(directory: QuestionChannel.directory(forSession: Session.ID(rawValue: sessionID)))
        defer { channel.clear() }
        // Announced as a server announces it, and left behind as a killed one leaves it.
        try FileManager.default.createDirectory(at: channel.directory, withIntermediateDirectories: true)
        try JSONEncoder().encode(QuestionChannel.Call(callID: "toolu_stale", questions: []))
            .write(to: channel.announceFile("toolu_stale"))
        #expect(try channel.pendingCalls().map(\.callID) == ["toolu_stale"])
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(startRequest(sessionID: sessionID, database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        #expect(try channel.pendingCalls().isEmpty)
    }

    /// Settings choosing another profile for the Phase affects new Sessions only: this one's follow-up
    /// runs on the profile it started with, although the one now chosen can't even be started.
    @Test func laterTurnsUseTheProfileTheSessionStartedWith() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn(),
            FakeAgent.expectPrompt("follow up"), FakeAgent.endTurn(),
        ])
        let other = {
            var other = AgentProfile(name: "Other", command: "/nonexistent/agent")
            other.recordConnect(of: other.launch, result: .passed(models: .empty))
            return other
        }()
        let config = LockIsolated(AppConfig(agentProfiles: [profile, other], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)]))
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withDependencies {
            $0.appConfigClient.load = { config.value }
        } operation: {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            config.withValue { $0.chooseAgentProfile(other.id, for: .phase(.design)) }
            _ = try await client.send(sendRequest(prompt: "follow up", session: session, database: database))
            await client.closeSession(session.id)
        }

        let row = try #require(try await database.read { db in try SessionRow.fetchOne(db) })
        #expect(row.agentProfileID == profile.id)
    }

    // MARK: Transcript

    @Test func consecutiveChunksAreMergedIntoOneRunAndThoughtsIntoTheirOwn() async throws {
        let rows = try await transcript(of: [
            FakeAgent.thoughtChunk("Let me "),
            FakeAgent.thoughtChunk("look."),
            FakeAgent.messageChunk("Reading "),
            FakeAgent.messageChunk("it."),
            FakeAgent.thoughtChunk("Hmm."),
            FakeAgent.messageChunk("Still "),
            FakeAgent.messageChunk("reading."),
            FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Read"]),
            FakeAgent.messageChunk("Done."),
        ])

        #expect(rows.messageRuns.map(\.kind) == ["thought", "message", "thought", "message", "message"])
        #expect(rows.messageRuns.map(\.text) == ["Let me look.", "Reading it.", "Hmm.", "Still reading.", "Done."])
        #expect(rows.messageRuns.map(\.position) == [0, 1, 2, 3, 5])
        #expect(rows.toolCalls.map(\.position) == [4])
        #expect(rows.turn.finalAnswer == "Done.")
        #expect(rows.turn.isError == false)
        #expect(rows.turn.durationMs == 0)
    }

    @Test func aLineTooLongForOneReadArrivesWhole() async throws {
        // Far bigger than a pipe's buffer, so the agent's line reaches us over many reads.
        let long = String(repeating: "0123456789", count: 50_000)
        let rows = try await transcript(of: [FakeAgent.messageChunk(long), FakeAgent.messageChunk(" and done.")])

        #expect(rows.messageRuns.map(\.text) == [long + " and done."])
    }

    @Test func aToolCallIsOneRowUpdatedInPlaceThroughItsLifecycle() async throws {
        let rows = try await transcript(of: [
            FakeAgent.update([
                "sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Read", "kind": "read",
                "status": "pending",
            ]),
            FakeAgent.messageChunk("Reading "),
            FakeAgent.update([
                "sessionUpdate": "tool_call_update", "toolCallId": "call-1", "title": "Read README.md",
                "status": "in_progress", "rawInput": ["path": "README.md"],
                "locations": [["path": "/repo/README.md"]],
            ]),
            FakeAgent.messageChunk("it."),
            FakeAgent.update([
                "sessionUpdate": "tool_call_update", "toolCallId": "call-1", "status": "completed",
                "content": [["type": "content", "content": ["type": "text", "text": "# Hercules"]]],
            ]),
        ])

        let call = try #require(rows.toolCalls.first)
        #expect(rows.toolCalls.count == 1)
        #expect(call.toolCallID == "call-1")
        #expect(call.title == "Read README.md")
        #expect(call.kind == "read")
        #expect(call.status == "completed")
        #expect(call.rawInput == #"{"path":"README.md"}"#)
        #expect(call.locations == #"[{"path":"/repo/README.md"}]"#)
        #expect(call.content == ##"[{"content":{"text":"# Hercules","type":"text"},"type":"content"}]"##)
        // Updating a call that already has its row doesn't start a new one, so the run it interrupted
        // carries on.
        #expect(rows.messageRuns.map(\.text) == ["Reading it."])
    }

    @Test func aLaterPlanReplacesTheTurnsPlan() async throws {
        let rows = try await transcript(of: [
            FakeAgent.update([
                "sessionUpdate": "plan",
                "entries": [["content": "Read the code", "priority": "high", "status": "in_progress"]],
            ]),
            FakeAgent.update([
                "sessionUpdate": "plan",
                "entries": [
                    ["content": "Read the code", "priority": "high", "status": "completed"],
                    ["content": "Write the test", "priority": "medium", "status": "pending"],
                ],
            ]),
        ])

        #expect(rows.plans.count == 1)
        let entries = try JSONValue(parsing: Data(try #require(rows.plans.first).entries.utf8))
        #expect(entries == [
            ["content": "Read the code", "priority": "high", "status": "completed"],
            ["content": "Write the test", "priority": "medium", "status": "pending"],
        ])
    }

    @Test func theTurnRecordsItsLatestUsage() async throws {
        let rows = try await transcript(of: [
            FakeAgent.update(["sessionUpdate": "usage_update", "used": 1_200, "size": 200_000]),
            FakeAgent.update([
                "sessionUpdate": "usage_update", "used": 5_300, "size": 200_000,
                "cost": ["amount": 0.25, "currency": "USD"],
            ]),
        ])

        #expect(rows.turn.contextTokens == 5_300)
        #expect(rows.turn.contextWindow == 200_000)
        #expect(rows.turn.costAmount == 0.25)
        #expect(rows.turn.costCurrency == "USD")
    }

    @Test func everyProjectedUpdateKeepsItsOriginalJSONBesideItsRow() async throws {
        let updates: [JSONValue] = [
            ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": "Hi"], "_meta": ["x": 1]],
            ["sessionUpdate": "agent_message_chunk", "content": ["type": "text", "text": " there"]],
            ["sessionUpdate": "available_commands_update", "availableCommands": []],
            ["sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Read"],
            ["sessionUpdate": "tool_call_update", "toolCallId": "call-1", "status": "completed"],
            ["sessionUpdate": "plan", "entries": []],
            ["sessionUpdate": "usage_update", "used": 1, "size": 2],
        ]
        let rows = try await transcript(of: updates.map(FakeAgent.update))

        let run = try #require(rows.messageRuns.first)
        let call = try #require(rows.toolCalls.first)
        let plan = try #require(rows.plans.first)
        // The update Hercules doesn't project isn't kept.
        #expect(rows.updates.map(\.sequence) == Array(0..<6))
        #expect(rows.updates.map(\.targetID) == [run.id, run.id, call.id, call.id, plan.id, rows.turn.id])
        #expect(try rows.updates.map { try JSONValue(parsing: Data($0.json.utf8)) } == updates.filter { $0["sessionUpdate"] != "available_commands_update" })
    }

    /// The Execute and Validate cards observe their counts, so a row the projection writes mid-Turn
    /// reaches them while the agent is still working.
    @Test func activityCountsUpdateWhileTheTurnStreams() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("build it", preamble: true),
            FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Edit"]),
            FakeAgent.update(["sessionUpdate": "tool_call_update", "toolCallId": "call-1", "status": "completed"]),
            FakeAgent.messageChunk("Edited."),
            FakeAgent.hang,
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.execute: .init(profile: profile.id)])
        let activity = Fetch(wrappedValue: [:], IssueActivityRequest(workflowID: workflowID), database: database)
        #expect(activity.wrappedValue[1] == nil)

        let turn = Task {
            try await withConfig(config, clock: ImmediateClock()) {
                try await client.start(StartRequest(
                    prompt: "build it",
                    worktree: FileManager.default.temporaryDirectory,
                    mode: .write,
                    database: database,
                    workflowID: workflowID,
                    kind: .execute,
                    issueNumber: 1
                ))
            }
        }

        try await eventually { activity.wrappedValue[1]?.tools == 1 && activity.wrappedValue[1]?.steps == 1 }
        let running = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(running.durationMs == nil)

        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }
    }

    @Test func streamedChunksReachTheDatabaseWhileTheTurnIsRunning() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Working on it"),
            FakeAgent.hang,
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])

        let turn = Task {
            try await withConfig(config, clock: ImmediateClock()) {
                try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            }
        }

        try await eventually {
            try database.read { db in try MessageRunRow.fetchAll(db) }.map(\.text) == ["Working on it"]
        }
        let running = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(running.isError == false)
        #expect(running.durationMs == nil)

        // Stopping the Turn kills the hung agent once its grace — no time at all here — runs out.
        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }
        let stopped = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(stopped.isError)
    }

    @Test func inputsAreAnExtraDirectoryAndLinkedFromThePrompt() async throws {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let inputs = InputBundle(root: root, relativePaths: ["phases/prd/prd.md"])
        let worktree = FileManager.default.temporaryDirectory
        let profile = try FakeAgent.profile(FakeAgent.opening(newSessionParams: [
            "cwd": .string(worktree.path),
            "additionalDirectories": [.string(root.path), .string(skillsFolder.path)],
        ]) + [
            [
                "expectRequest": [
                    "method": "session/prompt",
                    "params": [
                        "prompt": [
                            ["type": "text"],
                            ["type": "text", "text": "Build it"],
                            [
                                "type": "resource_link",
                                "name": "phases/prd/prd.md",
                                "uri": .string(root.appending(path: "phases/prd/prd.md").absoluteString),
                            ],
                        ],
                    ],
                ],
            ],
            FakeAgent.endTurn(),
        ])
        let client = LiveAgentClient()

        let session = try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.execute: .init(profile: profile.id)])) {
            try await client.start(StartRequest(
                prompt: "Build it",
                worktree: worktree,
                mode: .write,
                inputs: inputs,
                database: database,
                workflowID: workflowID,
                kind: .execute
            ))
        }
        await client.closeSession(session.id)
    }

    // MARK: Skills

    /// ADR 0013: the Skill's folder is one of the Session's extra directories, and the first Turn's
    /// prompt leads with the preamble — the house rules, the switched-on tools and the Skill — ahead of
    /// the user's text, which the Turn's row records as typed, beside the Skill.
    @Test func theSkillsFolderIsAnExtraDirectoryAndTheFirstPromptLeadsWithThePreamble() async throws {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let skill = loadSkill(.grillMe)
        let preamble = try #require(try TurnPreamble.text(
            for: TurnSetup(switchedOn: nil, askUser: true, skill: skill.fileUrl), after: nil
        ))
        let profile = try FakeAgent.profile(FakeAgent.opening(newSessionParams: [
            "additionalDirectories": [.string(skillsFolder.path)],
        ]) + [
            FakeAgent.expectPrompt([
                ["type": "text", "text": .string(preamble)],
                ["type": "text", "text": "What are we building?"],
            ]),
            FakeAgent.endTurn(),
        ])
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(StartRequest(
                prompt: "What are we building?", worktree: FileManager.default.temporaryDirectory,
                mode: .readOnly, database: database, workflowID: workflowID, kind: .design, skill: skill,
                onQuestion: { _ in .cancelled }
            ))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(turn.userPrompt == "What are we building?")
        #expect(turn.skillPath == skill.fileUrl.path)
    }

    /// A later Turn under another Skill — Allocate carving in the grill's Session — is led by a note
    /// carrying the new Skill, and one where nothing changed carries nothing but the user's text.
    @Test func aLaterTurnIsLedByANoteOnlyWhenItsSkillOrToolsChanged() async throws {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let grill = loadSkill(.grillMe)
        let carve = loadSkill(.toIssues)
        let note = try #require(try TurnPreamble.text(
            for: TurnSetup(switchedOn: nil, askUser: true, skill: carve.fileUrl),
            after: TurnSetup(switchedOn: nil, askUser: true, skill: grill.fileUrl)
        ))
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn(),
            FakeAgent.expectPrompt("more"), FakeAgent.endTurn(),
            FakeAgent.expectPrompt([["type": "text", "text": .string(note)], ["type": "text", "text": "carve"]]),
            FakeAgent.endTurn(),
        ])
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(StartRequest(
                prompt: "hello", worktree: FileManager.default.temporaryDirectory, mode: .readOnly,
                database: database, workflowID: workflowID, kind: .design, skill: grill, onQuestion: Self.answering
            ))
            _ = try await client.send(sendRequest(prompt: "more", session: session, database: database, skill: grill))
            _ = try await client.send(sendRequest(prompt: "carve", session: session, database: database, skill: carve))
            await client.closeSession(session.id)
        }
    }

    /// A reconnected Session is given the folder of every Skill again when it is reopened, with
    /// `session/resume` or, on an agent that only loads, `session/load`.
    @Test(arguments: [true, false])
    func aReconnectedSessionIsGivenTheFolderOfEverySkill(resumable: Bool) async throws {
        let skill = loadSkill(.implementIssue)
        let logged = try await startThenReopen(
            skill: skill, resumable: resumable, extraDirectories: true,
            directories: [.string(skillsFolder.path)]
        )
        #expect(logged.isEmpty)
    }

    /// An agent that doesn't advertise extra directories still gets them on `session/new`, and on
    /// `session/resume` or `session/load` — Grok takes them regardless — and each time the Session opens
    /// the unified log says so.
    @Test(arguments: [true, false])
    func anAgentThatDoesntAdvertiseExtraDirectoriesIsSentThemAnyway(resumable: Bool) async throws {
        let skill = loadSkill(.implementIssue)
        let sessionID = UUID()
        let logged = try await startThenReopen(
            skill: skill, resumable: resumable, extraDirectories: false,
            directories: [.string(skillsFolder.path)], sessionID: sessionID
        )
        let opened = UnadvertisedDirectories(
            sessionID: Session.ID(rawValue: sessionID), profile: "Fake", directories: [skillsFolder]
        )
        #expect(logged == [opened, opened])
    }

    /// Starts a Session under `skill` on an agent that takes extra directories when `extraDirectories`, and
    /// reopens it on a fresh process with `session/resume` when `resumable` and `session/load` otherwise.
    /// Both `session/new` and the reopen must carry `directories` as their `additionalDirectories`.
    /// Returns the Sessions logged as opened with extra directories their agent doesn't advertise.
    private func startThenReopen(
        skill: SkillResource,
        resumable: Bool,
        extraDirectories: Bool,
        directories: JSONValue,
        sessionID: UUID = UUID()
    ) async throws -> [UnadvertisedDirectories] {
        let reopen: JSONValue = resumable ? "session/resume" : "session/load"
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.initialize(extraDirectories: extraDirectories)
                + FakeAgent.newSession(params: ["additionalDirectories": directories])
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()],
            FakeAgent.initialize(resume: resumable, load: !resumable, extraDirectories: extraDirectories) + [
                [
                    "expectRequest": [
                        "method": reopen,
                        "params": ["sessionId": .string(FakeAgent.sessionID), "additionalDirectories": directories],
                    ],
                ],
                ["respond": ["to": reopen, "result": [:]]],
                FakeAgent.expectPrompt("again"), FakeAgent.endTurn(),
            ],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let logged = LockIsolated<[UnadvertisedDirectories]>([])

        try await withDependencies {
            $0.unadvertisedDirectoriesLog = UnadvertisedDirectoriesLog { opened in logged.withValue { $0.append(opened) } }
        } operation: {
            try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
                let first = LiveAgentClient()
                _ = try await first.start(StartRequest(
                    prompt: "hello", worktree: FileManager.default.temporaryDirectory, mode: .write,
                    database: database, workflowID: workflowID, kind: .design, sessionID: sessionID, skill: skill
                ))
                await first.closeSession(Session.ID(rawValue: sessionID))

                let restarted = LiveAgentClient()
                let session = try await restarted.send(SendRequest(
                    prompt: "again", session: reopened(sessionID), database: database, skill: skill
                ))
                await restarted.closeSession(session.id)
            }
        }
        return logged.value
    }

    /// One permission request of each kind that matters to the policy, with the option a `readOnly`
    /// Session's answer picks. A `write` Session's answer picks `allow` for all of them.
    private static let permissionRequests: [(toolCall: JSONValue, readOnlyChoice: String)] = [
        (["toolCallId": "call-edit", "kind": "edit", "title": "Edit README.md"], "reject"),
        (["toolCallId": "call-delete", "kind": "delete", "title": "Delete build.log"], "reject"),
        (["toolCallId": "call-move", "kind": "move", "title": "Move a.swift to b.swift"], "reject"),
        (["toolCallId": "call-read", "kind": "read", "title": "Read README.md"], "allow"),
        (
            ["toolCallId": "call-gh", "kind": "execute", "title": "gh issue view 3", "rawInput": ["command": "gh issue view 3"]],
            "allow"
        ),
        (
            ["toolCallId": "call-rm", "kind": "execute", "title": "rm -rf build", "rawInput": ["command": "rm -rf build"]],
            "reject"
        ),
    ]

    @Test(arguments: [AgentMode.write, .readOnly])
    func everyPermissionRequestIsAnsweredByPolicyAndLogged(mode: AgentMode) async throws {
        let exchanges = Self.permissionRequests.enumerated().flatMap { index, request -> [JSONValue] in
            let chosen = mode == .write ? "allow" : request.readOnlyChoice
            return [
                [
                    "request": [
                        "id": .string("permission-\(index)"),
                        "method": "session/request_permission",
                        "params": [
                            "sessionId": .string(FakeAgent.sessionID),
                            "toolCall": request.toolCall,
                            "options": [
                                ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                                ["optionId": "allow-always", "name": "Always allow", "kind": "allow_always"],
                                ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
                            ],
                        ],
                    ],
                ],
                [
                    "expectResponse": [
                        "id": .string("permission-\(index)"),
                        "result": ["outcome": ["outcome": "selected", "optionId": .string(chosen)]],
                    ],
                ],
            ]
        }
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("look around", preamble: true)] + exchanges + [FakeAgent.endTurn()])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()
        let decisions = LockIsolated<[PermissionDecision]>([])

        let session = try await withDependencies {
            $0.permissionLog = PermissionLog { decision in decisions.withValue { $0.append(decision) } }
        } operation: {
            try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
                try await client.start(startRequest(
                    prompt: "look around",
                    mode: mode,
                    sessionID: sessionID,
                    database: database,
                    workflowID: workflowID
                ))
            }
        }
        await client.closeSession(session.id)

        let refused: Set<ToolCallId> = mode == .write ? [] : ["call-edit", "call-delete", "call-move", "call-rm"]
        let requests: [(toolCallID: ToolCallId, kind: ToolKind, title: String, command: ToolCallCommand?)] = [
            ("call-edit", .edit, "Edit README.md", nil),
            ("call-delete", .delete, "Delete build.log", nil),
            ("call-move", .move, "Move a.swift to b.swift", nil),
            ("call-read", .read, "Read README.md", nil),
            ("call-gh", .execute, "gh issue view 3", .shell("gh issue view 3")),
            ("call-rm", .execute, "rm -rf build", .shell("rm -rf build")),
        ]
        let expected = requests.map { toolCallID, kind, title, command in
            PermissionDecision(
                sessionID: Session.ID(rawValue: sessionID),
                toolCallID: toolCallID,
                title: title,
                kind: kind,
                command: command,
                verdict: refused.contains(toolCallID) ? .refuse : .allow,
                optionID: refused.contains(toolCallID) ? "reject" : "allow"
            )
        }
        #expect(decisions.value == expected)
    }

    @Test func aRequestOfferingNoOptionForTheVerdictIsAnsweredCancelled() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("edit", preamble: true),
            [
                "request": [
                    "id": "permission-1",
                    "method": "session/request_permission",
                    "params": [
                        "sessionId": .string(FakeAgent.sessionID),
                        "toolCall": ["toolCallId": "call-1", "kind": "edit"],
                        "options": [["optionId": "allow", "name": "Allow", "kind": "allow_once"]],
                    ],
                ],
            ],
            ["expectResponse": ["id": "permission-1", "result": ["outcome": ["outcome": "cancelled"]]]],
            FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        let session = try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            try await client.start(startRequest(prompt: "edit", mode: .readOnly, database: database, workflowID: workflowID))
        }
        await client.closeSession(session.id)
    }

    @Test func eachVerdictIsRecordedOnItsToolCallWhicheverArrivesFirst() async throws {
        func permission(_ index: Int, _ toolCall: JSONValue, chosen: String) -> [JSONValue] {
            [
                [
                    "request": [
                        "id": .string("permission-\(index)"),
                        "method": "session/request_permission",
                        "params": [
                            "sessionId": .string(FakeAgent.sessionID),
                            "toolCall": toolCall,
                            "options": [
                                ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                                ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
                            ],
                        ],
                    ],
                ],
                [
                    "expectResponse": [
                        "id": .string("permission-\(index)"),
                        "result": ["outcome": ["outcome": "selected", "optionId": .string(chosen)]],
                    ],
                ],
            ]
        }
        let profile = try FakeAgent.profile(
            FakeAgent.opening() + [FakeAgent.expectPrompt("look around", preamble: true)]
                // The call's row first, then the request.
                + [FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-edit", "title": "Edit README.md", "kind": "edit"])]
                + permission(0, ["toolCallId": "call-edit", "kind": "edit", "title": "Edit README.md"], chosen: "reject")
                // The request first, then the call's row, then an update the verdict must survive.
                + permission(1, ["toolCallId": "call-read", "kind": "read", "title": "Read README.md"], chosen: "allow")
                + [
                    FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-read", "title": "Read README.md", "kind": "read"]),
                    FakeAgent.update(["sessionUpdate": "tool_call_update", "toolCallId": "call-read", "status": "completed"]),
                    // A call the agent never asked about.
                    FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-search", "title": "Search", "kind": "search"]),
                    FakeAgent.endTurn(),
                ]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        let session = try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            try await client.start(startRequest(prompt: "look around", mode: .readOnly, database: database, workflowID: workflowID))
        }
        await client.closeSession(session.id)

        let toolCalls = try await database.read { db in try ToolCallRow.order(by: \.position).fetchAll(db) }
        #expect(toolCalls.map(\.toolCallID) == ["call-edit", "call-read", "call-search"])
        #expect(toolCalls.map(\.permissionValue) == [.refused, .allowed, nil])
        #expect(toolCalls.map(\.status) == ["pending", "completed", "pending"])
    }

    // MARK: Turn failures

    @Test func aCrashFailsTheTurnWithTheTailOfTheAgentsStderr() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Partial"),
            ["exit": ["status": 1, "stderr": "Error: the model provider went away"]],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            await expect(throws: AgentError.agentExited(stderrTail: "Error: the model provider went away")) {
                try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            }
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(turn.isError)
        let runs = try await database.read { db in try MessageRunRow.fetchAll(db) }
        #expect(runs.map(\.text) == ["Partial"])
    }

    @Test func aPromptTheAgentRefusesFailsTheTurnButKeepsTheSession() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            ["respond": ["to": "session/prompt", "error": ["code": -32603, "message": "Overloaded"]]],
            // The refused prompt may never have reached the agent, so the retry leads with the preamble.
            FakeAgent.expectPrompt("retry", preamble: true),
            FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            await expect(throws: AgentError.turnFailed(message: "Overloaded")) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
            let session = Session(id: Session.ID(rawValue: sessionID), worktree: root, mode: .write, kind: .design)
            _ = try await client.send(sendRequest(prompt: "retry", session: session, database: database))
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.isError) == [true, false])
    }

    @Test func anAgentNotLoggedInWhenOpeningTheSessionFailsTheStartAndDisconnectsTheProfileAsNotLoggedIn() async throws {
        let profile = try FakeAgent.profile(FakeAgent.initialize() + [
            ["expectRequest": ["method": "session/new"]],
            ["respond": ["to": "session/new", "error": ["code": -32000, "message": "Authentication required"]]],
        ])
        let config = try await expectStartFails(profile: profile, with: .sessionNotCreated(
            reason: "The agent refused to open the Session: Authentication required",
            stderrTail: ""
        ))
        #expect(config.agentProfiles.first?.connection == .disconnected(.notLoggedIn))
    }

    @Test func anAgentNotLoggedInWhenPromptedFailsTheTurnAndDisconnectsTheProfileAsNotLoggedIn() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            ["respond": ["to": "session/prompt", "error": ["code": -32000, "message": "Authentication required"]]],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = LockIsolated(AppConfig(agentProfiles: [profile], allPhasesAgentChoice: .init(profile: profile.id)))

        try await withDependencies {
            $0.appConfigClient.load = { config.value }
            $0.appConfigClient.save = { config.setValue($0) }
        } operation: {
            let sessionID = UUID()
            await expect(throws: AgentError.turnFailed(message: "Authentication required")) {
                try await client.start(startRequest(sessionID: sessionID, database: database, workflowID: workflowID))
            }
            await client.closeSession(Session.ID(rawValue: sessionID))
        }

        #expect(config.value.agentProfiles.first?.connection == .disconnected(.notLoggedIn))
    }

    @Test func aPromptRefusedForAnotherReasonLeavesTheProfileConnected() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            ["respond": ["to": "session/prompt", "error": ["code": -32603, "message": "Overloaded"]]],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = LockIsolated(AppConfig(agentProfiles: [profile], allPhasesAgentChoice: .init(profile: profile.id)))

        try await withDependencies {
            $0.appConfigClient.load = { config.value }
            $0.appConfigClient.save = { config.setValue($0) }
        } operation: {
            let sessionID = UUID()
            await expect(throws: AgentError.turnFailed(message: "Overloaded")) {
                try await client.start(startRequest(sessionID: sessionID, database: database, workflowID: workflowID))
            }
            await client.closeSession(Session.ID(rawValue: sessionID))
        }

        #expect(config.value.agentProfiles == [profile])
    }

    @Test func anAgentThatExitsWhileStartingLeavesTheProfileConnected() async throws {
        let profile = try FakeAgent.profile(FakeAgent.initialize() + [
            ["expectRequest": ["method": "session/new"]],
            ["exit": ["status": 1, "stderr": "boom"]],
        ])
        let config = try await expectStartFails(profile: profile, with: .sessionNotCreated(
            reason: "The agent exited before opening the Session.",
            stderrTail: "boom"
        ))
        #expect(config.agentProfiles == [profile])
    }

    @Test func aStopReasonOtherThanEndTurnFailsTheTurn() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn("refusal")])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()

        await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            await expect(throws: AgentError.turnStopped(stopReason: "refusal")) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
        }
        await client.closeSession(Session.ID(rawValue: sessionID))

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(turn.isError)
    }

    @Test func aRateLimitStopReasonFailsTheTurnAsARateLimit() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Starting on it"),
            FakeAgent.endTurn("rate_limit"),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()

        await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            await expect(throws: AgentError.rateLimited) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
        }
        await client.closeSession(Session.ID(rawValue: sessionID))

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(turn.isError)
    }

    // MARK: Reconnect

    @Test func afterACrashTheNextSendStartsAFreshProcessAndResumesTheSession() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [
                FakeAgent.expectPrompt("hello", preamble: true),
                FakeAgent.messageChunk("Partial"),
                ["exit": ["status": 1, "stderr": "Error: the model provider went away"]],
            ],
            FakeAgent.resuming() + [
                FakeAgent.expectPrompt("again"),
                FakeAgent.messageChunk("Back"),
                FakeAgent.endTurn(),
            ],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            await expect(throws: AgentError.agentExited(stderrTail: "Error: the model provider went away")) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
            let session = reopened(sessionID)
            _ = try await client.send(sendRequest(prompt: "again", session: session, database: database))
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.userPrompt) == ["again", "hello"])
        #expect(turns.map(\.isError) == [false, true])
        #expect(turns.first?.finalAnswer == "Back")
    }

    /// A new client instance knows nothing of the Session but its row, as after an app restart.
    @Test func aSessionOpenedByANewClientReconnectsWithResumeWhenTheAgentOffersIt() async throws {
        try await reconnectAfterRestart(reopening: FakeAgent.resuming())
    }

    @Test func aSessionOpenedByANewClientReconnectsWithLoadWhenTheAgentCantResume() async throws {
        try await reconnectAfterRestart(reopening: FakeAgent.loading())
    }

    @Test func historyTheAgentReplaysOnLoadAddsNoTranscriptRows() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [
                FakeAgent.expectPrompt("hello", preamble: true),
                FakeAgent.thoughtChunk("Hmm."),
                FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Read"]),
                FakeAgent.messageChunk("Hi"),
                FakeAgent.endTurn(),
            ],
            FakeAgent.loading(replaying: [
                FakeAgent.update(["sessionUpdate": "user_message_chunk", "content": ["type": "text", "text": "hello"]]),
                FakeAgent.thoughtChunk("Hmm."),
                FakeAgent.update(["sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Read"]),
                FakeAgent.messageChunk("Hi"),
            ]) + [
                FakeAgent.expectPrompt("again"),
                FakeAgent.messageChunk("Again"),
                FakeAgent.endTurn(),
            ],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let first = LiveAgentClient()
            _ = try await first.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            await first.closeSession(Session.ID(rawValue: sessionID))

            let restarted = LiveAgentClient()
            _ = try await restarted.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            await restarted.closeSession(Session.ID(rawValue: sessionID))
        }

        let (turns, runs, toolCalls, updates) = try await database.read { db in
            (
                try TurnRow.fetchCount(db),
                try MessageRunRow.fetchAll(db),
                try ToolCallRow.fetchCount(db),
                try SessionUpdateRow.fetchCount(db)
            )
        }
        #expect(turns == 2)
        #expect(runs.map(\.text).sorted() == ["Again", "Hi", "Hmm."])
        #expect(toolCalls == 1)
        #expect(updates == 4)
    }

    /// Settings choosing another profile for the Phase affects new Sessions only: reconnecting starts
    /// the profile the Session recorded, although the one now chosen can't even be started.
    @Test func reconnectUsesTheProfileTheSessionRecorded() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()],
            FakeAgent.resuming() + [FakeAgent.expectPrompt("again"), FakeAgent.endTurn()],
        ])
        let other = {
            var other = AgentProfile(name: "Other", command: "/nonexistent/agent")
            other.recordConnect(of: other.launch, result: .passed(models: .empty))
            return other
        }()
        let config = LockIsolated(AppConfig(agentProfiles: [profile, other], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)]))
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()

        try await withDependencies {
            $0.appConfigClient.load = { config.value }
        } operation: {
            let first = LiveAgentClient()
            _ = try await first.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            await first.closeSession(Session.ID(rawValue: sessionID))
            config.withValue { $0.chooseAgentProfile(other.id, for: .phase(.design)) }

            let restarted = LiveAgentClient()
            _ = try await restarted.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            await restarted.closeSession(Session.ID(rawValue: sessionID))
        }

        let turns = try await database.read { db in try TurnRow.fetchAll(db) }
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { !$0.isError })
    }

    @Test func aSessionWhoseProfileWasDeletedCantReconnect() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let first = LiveAgentClient()
            _ = try await first.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            await first.closeSession(Session.ID(rawValue: sessionID))
        }
        await withConfig(AppConfig()) {
            await expect(throws: AgentError.agentProfileDeleted(id: profile.id)) {
                try await LiveAgentClient().send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            }
        }
    }

    @Test func aSessionWithoutARecordedAgentSessionCantReconnect() async throws {
        let (database, _, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let session = reopened(UUID())

        await withConfig(AppConfig()) {
            await expect(throws: AgentError.sessionNotConnected(id: session.id)) {
                try await LiveAgentClient().send(sendRequest(prompt: "again", session: session, database: database))
            }
        }
    }

    @Test func anAgentRefusingToReopenTheSessionFailsWithItsMessage() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()],
            FakeAgent.initialize() + [
                ["expectRequest": ["method": "session/resume"]],
                ["respond": ["to": "session/resume", "error": ["code": -32002, "message": "Session not found"]]],
            ],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let first = LiveAgentClient()
            _ = try await first.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            await first.closeSession(Session.ID(rawValue: sessionID))

            await expect(throws: .sessionNotReopened(reason: "The agent refused to reopen the Session: Session not found", stderrTail: "")) {
                try await LiveAgentClient().send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            }
        }
        #expect(try await database.read { db in try TurnRow.fetchCount(db) } == 1)
    }

    // MARK: Close

    @Test(arguments: [SessionKind.execute, .validate])
    func anUnattendedSessionsProcessHasExitedOnceItsTurnReturns(kind: SessionKind) async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("review it", preamble: true), FakeAgent.endTurn()])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        _ = try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [kind.phase: .init(profile: profile.id)])) {
            try await client.start(startRequest(prompt: "review it", kind: kind, database: database, workflowID: workflowID))
        }

        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func anUnattendedSessionsProcessHasExitedOnceAFailedTurnReturns() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("build it", preamble: true), FakeAgent.endTurn("refusal")])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.execute: .init(profile: profile.id)])) {
            await expect(throws: AgentError.turnStopped(stopReason: "refusal")) {
                try await client.start(startRequest(prompt: "build it", kind: .execute, database: database, workflowID: workflowID))
            }
        }

        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    /// Whether a process is kept is the Turn's attendedness, not the Session's kind: an Open Session
    /// sheet's Turn on a behind-the-scenes Session keeps its process for the next one, as a Chat's does.
    @Test(arguments: [SessionKind.execute, .validate])
    func anAttendedTurnOnAnUnattendedKindKeepsItsProcessForTheNextTurn(kind: SessionKind) async throws {
        // One handshake and one `session/new`: a fresh process would expect its own, and `session/load`.
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("fix it", preamble: true), FakeAgent.endTurn(),
            FakeAgent.expectPrompt("and commit"), FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [kind.phase: .init(profile: profile.id)])) {
            let session = try await client.start(startRequest(
                prompt: "fix it", kind: kind, attended: true, database: database, workflowID: workflowID
            ))
            let pid = try FakeAgent.processID(of: profile)
            #expect(FakeAgent.isRunning(pid))

            _ = try await client.send(sendRequest(prompt: "and commit", session: session, attended: true, database: database))
            #expect(try FakeAgent.processIDs(of: profile) == [pid])
            #expect(FakeAgent.isRunning(pid))
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.fetchAll(db) }
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { !$0.isError })
    }

    /// The sheet is dismissed between Turns: its Session's process closes at once, and the Session
    /// reconnects on its next Turn.
    @Test func closingAnIdleSessionClosesItsProcessAtOnceAndItsNextTurnReconnects() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("fix it", preamble: true), FakeAgent.endTurn()],
            FakeAgent.resuming() + [FakeAgent.expectPrompt("again"), FakeAgent.endTurn()],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.execute: .init(profile: profile.id)])) {
            let session = try await client.start(startRequest(
                prompt: "fix it", kind: .execute, attended: true, database: database, workflowID: workflowID
            ))
            let first = try FakeAgent.processID(of: profile)
            #expect(FakeAgent.isRunning(first))

            await client.closeSession(session.id)
            #expect(!FakeAgent.isRunning(first))

            _ = try await client.send(sendRequest(prompt: "again", session: session, attended: true, database: database))
            #expect(try FakeAgent.processIDs(of: profile).count == 2)
            await client.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.fetchAll(db) }
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { !$0.isError })
    }

    /// A Session closed while its attended Turn is under way keeps its process until the Turn ends, then
    /// closes it rather than keeping it for the idle timeout.
    @Test func closingABusySessionClosesItsProcessOnceItsTurnEnds() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("fix it", preamble: true),
            FakeAgent.messageChunk("Working"),
            ["expectNotification": ["method": "session/cancel"]],
            FakeAgent.endTurn("cancelled"),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.execute: .init(profile: profile.id)])
        let sessionID = UUID()

        let turn = Task {
            try await withConfig(config) {
                try await client.start(startRequest(
                    prompt: "fix it", kind: .execute, attended: true, sessionID: sessionID,
                    database: database, workflowID: workflowID
                ))
            }
        }
        try await eventually { try messageRuns(in: database) == ["Working"] }
        let pid = try FakeAgent.processID(of: profile)

        await client.closeSession(Session.ID(rawValue: sessionID))
        #expect(FakeAgent.isRunning(pid))

        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }
        #expect(!FakeAgent.isRunning(pid))
    }

    @Test func aChatsProcessClosesAfterTheIdleTimeoutAndItsNextSendReconnects() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.messageChunk("Hi"), FakeAgent.endTurn()],
            FakeAgent.resuming() + [FakeAgent.expectPrompt("again"), FakeAgent.messageChunk("Back"), FakeAgent.endTurn()],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let clock = TestClock()
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)]), clock: clock) {
            _ = try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            let first = try FakeAgent.processID(of: profile)
            #expect(FakeAgent.isRunning(first))

            let idle = try await advance(clock, by: .seconds(30)) { !FakeAgent.isRunning(first) }
            #expect(idle >= LiveAgentClient.chatIdleTimeout)

            _ = try await client.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            #expect(try FakeAgent.processIDs(of: profile).count == 2)
            await client.closeSession(Session.ID(rawValue: sessionID))
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.finalAnswer) == ["Back", "Hi"])
        #expect(turns.allSatisfy { !$0.isError })
    }

    @Test func aTurnBeforeTheIdleTimeoutKeepsTheChatsProcess() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn(),
            FakeAgent.expectPrompt("again"), FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let clock = TestClock()
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)]), clock: clock) {
            _ = try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            try await Task.sleep(for: .milliseconds(10))
            await clock.advance(by: LiveAgentClient.chatIdleTimeout - .seconds(1))
            // On the same process: a fresh one would expect its own handshake.
            _ = try await client.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))

            // The idle timeout starts over from the Turn that just ended.
            await clock.advance(by: .seconds(1))
            try await Task.sleep(for: .milliseconds(50))
            #expect(FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
            await client.closeSession(Session.ID(rawValue: sessionID))
        }
    }

    /// A GitHub token saved or cleared in Settings reaches a Chat's next Turn, although its process is
    /// still running: that process is replaced by one started with the current environment.
    @Test func aChatsNextTurnAfterTheAgentEnvironmentChangesRunsOnAFreshProcess() async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()],
            FakeAgent.resuming() + [FakeAgent.expectPrompt("again"), FakeAgent.endTurn()],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()
        let environment = LockIsolated(AgentEnvironment())

        try await withDependencies {
            $0.agentEnvironmentClient.environment = { environment.value }
        } operation: {
            try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
                _ = try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
                let first = try FakeAgent.processID(of: profile)

                environment.setValue(AgentEnvironment(variables: ["GH_TOKEN": "github_pat_123"]))
                _ = try await client.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))

                #expect(try FakeAgent.processIDs(of: profile).count == 2)
                #expect(!FakeAgent.isRunning(first))
                await client.closeSession(Session.ID(rawValue: sessionID))
            }
        }

        let turns = try await database.read { db in try TurnRow.fetchAll(db) }
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { !$0.isError })
    }

    /// What closing a Workflow window does to the agents behind its Chats.
    @Test func closingAWorkflowClosesItsSessionsProcessesAndNoOthers() async throws {
        let script = FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        let ours = try FakeAgent.profile(script)
        let theirs = try FakeAgent.profile(script)
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let (otherDatabase, otherWorkflowID, otherRoot) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: otherRoot) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [ours], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: ours.id)])) {
            _ = try await client.start(startRequest(database: database, workflowID: workflowID))
        }
        let other = try await withConfig(AppConfig(agentProfiles: [theirs], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: theirs.id)])) {
            try await client.start(startRequest(database: otherDatabase, workflowID: otherWorkflowID))
        }

        await client.closeWorkflow(workflowID)

        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: ours)))
        #expect(FakeAgent.isRunning(try FakeAgent.processID(of: theirs)))
        await client.closeSession(other.id)
    }

    /// A window closing stops its Chats' Turns as well as closing them, so a process whose Turn is still
    /// coming down is closed as soon as the Turn has ended.
    @Test func closingAWorkflowMidTurnClosesTheProcessOnceTheTurnEnds() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Working"),
            ["expectNotification": ["method": "session/cancel"]],
            FakeAgent.endTurn("cancelled"),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])

        let turn = Task {
            try await withConfig(config) {
                try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            }
        }
        try await eventually { try messageRuns(in: database) == ["Working"] }
        let pid = try FakeAgent.processID(of: profile)

        await client.closeWorkflow(workflowID)
        #expect(FakeAgent.isRunning(pid))

        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }
        #expect(!FakeAgent.isRunning(pid))
    }

    // MARK: Stop

    @Test func aStoppedTurnWhoseAgentHonoursCancelEndsAsCancelledAndKeepsItsProcess() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Working"),
            ["expectNotification": ["method": "session/cancel", "params": ["sessionId": .string(FakeAgent.sessionID)]]],
            FakeAgent.endTurn("cancelled"),
            FakeAgent.expectPrompt("again"),
            FakeAgent.endTurn(),
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        // Never advanced, so the grace never runs out: nothing but the agent's answer can end the Turn.
        let clock = TestClock()
        let sessionID = UUID()

        let turn = Task {
            try await withConfig(config, clock: clock) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
        }
        try await eventually { try messageRuns(in: database) == ["Working"] }
        let pid = try FakeAgent.processID(of: profile)

        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }

        #expect(FakeAgent.isRunning(pid))
        let stopped = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(stopped.isError)
        // The next Turn runs on the same process: a fresh one would expect its own handshake.
        try await withConfig(config, clock: clock) {
            _ = try await client.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
        }
        #expect(try FakeAgent.processIDs(of: profile) == [pid])
        await client.closeSession(Session.ID(rawValue: sessionID))
    }

    @Test func aStoppedTurnWhoseAgentIgnoresCancelIsKilledAfterTheGrace() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Working"),
            ["expectNotification": ["method": "session/cancel"]],
            FakeAgent.thoughtChunk("Carrying on."),
            FakeAgent.hang,
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        let clock = TestClock()
        let ended = LockIsolated(false)

        let turn = Task {
            defer { ended.setValue(true) }
            return try await withConfig(config, clock: clock) {
                try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            }
        }
        try await eventually { try messageRuns(in: database) == ["Working"] }
        let pid = try FakeAgent.processID(of: profile)

        turn.cancel()
        // The agent heard the cancel, and carries on regardless.
        try await eventually { try messageRuns(in: database) == ["Working", "Carrying on."] }
        #expect(FakeAgent.isRunning(pid))
        #expect(!ended.value)

        let grace = try await advance(clock, by: .milliseconds(500)) { ended.value }
        #expect(grace >= LiveAgentClient.stopGrace)
        await expect(throws: AgentError.cancelled) { try await turn.value }
        #expect(!FakeAgent.isRunning(pid))
    }

    @Test func aStoppedTurnWhoseAgentAnswersCancelWithAnErrorEndsAsCancelled() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("hello", preamble: true),
            FakeAgent.messageChunk("Working"),
            ["expectNotification": ["method": "session/cancel"]],
            ["respond": ["to": "session/prompt", "error": ["code": -32800, "message": "Request cancelled"]]],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        let sessionID = UUID()

        let turn = Task {
            try await withConfig(config, clock: TestClock()) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
        }
        try await eventually { try messageRuns(in: database) == ["Working"] }

        turn.cancel()
        await expect(throws: AgentError.cancelled) { try await turn.value }
        await client.closeSession(Session.ID(rawValue: sessionID))
    }

    @Test func aTurnStoppedWhileTheAgentIsStartingEndsAsCancelledAndFreesTheSession() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        let sessionID = UUID()

        let turn = Task {
            // Stopped before the agent has even started.
            withUnsafeCurrentTask { $0?.cancel() }
            return try await withConfig(config) {
                try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            }
        }
        await expect(throws: AgentError.cancelled) { try await turn.value }

        // No agent is left behind, and the Session isn't left busy.
        let pids = (try? FakeAgent.processIDs(of: profile)) ?? []
        #expect(pids.allSatisfy { !FakeAgent.isRunning($0) })
        #expect(try await database.read { db in try SessionRow.fetchCount(db) } == 0)
        let session = try await withConfig(config) {
            try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
        }
        await client.closeSession(session.id)
    }

    // MARK: Models

    /// The Phase's model goes to the agent through the option its `session/new` answer names — not the
    /// id connecting the profile saw — before the first prompt, which a later `set_config_option` would
    /// arrive after and fail the script.
    @Test func aNewSessionIsPutOnItsPhasesModelBeforeItsFirstPrompt() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.opening(models: ["opus", "sonnet"], modelOptionID: "model-2")
                + FakeAgent.setModel("sonnet", optionID: "model-2")
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(
            agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id, model: "sonnet")]
        )) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    /// "Agent default" sends nothing: a `set_config_option` where the script expects the prompt would fail
    /// the Turn.
    @Test func aPhaseOnTheAgentDefaultSetsNoModel() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.opening(models: ["opus", "sonnet"]) + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    /// Only the chosen Phase's model is set: another Phase's choice doesn't reach this Session.
    @Test func anotherPhasesModelIsntSet() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.opening(models: ["opus", "sonnet"]) + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(
            agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id), .execute: .init(model: "sonnet")]
        )) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }
    }

    /// While the choice for all Phases is in use, a Session of every kind — review Personas and the test
    /// chat among them — is put on its model, not on the one its Phase kept from when it was off.
    @Test(arguments: SessionKind.allCases)
    func aSessionOfEachKindIsPutOnTheChoiceForAllPhasesWhileItIsInUse(kind: SessionKind) async throws {
        try await expectSessionPutOnSonnet(kind: kind, config: { profile in
            AppConfig(
                agentProfiles: [profile],
                allPhasesAgentChoice: .init(profile: profile.id, model: "sonnet"),
                phaseAgentChoices: [kind.phase: .init(profile: profile.id, model: "haiku")]
            )
        })
    }

    /// While the choice for all Phases is off, a Session of every kind is put on its own Phase's model.
    @Test(arguments: SessionKind.allCases)
    func aSessionOfEachKindIsPutOnItsPhasesChoiceWhileTheChoiceForAllPhasesIsOff(kind: SessionKind) async throws {
        try await expectSessionPutOnSonnet(kind: kind, config: { profile in
            AppConfig(
                agentProfiles: [profile],
                allPhasesAgentChoice: .init(profile: profile.id, model: "haiku"),
                usesAllPhasesAgentChoice: false,
                phaseAgentChoices: [kind.phase: .init(profile: profile.id, model: "sonnet")]
            )
        })
    }

    /// Starts a Session of `kind` on an agent that expects to be put on Sonnet, and on nothing else, before
    /// its first prompt.
    private func expectSessionPutOnSonnet(kind: SessionKind, config: (AgentProfile) -> AppConfig) async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.opening(models: ["opus", "sonnet", "haiku"])
                + FakeAgent.setModel("sonnet")
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(config(profile)) {
            let session = try await client.start(startRequest(prompt: "hello", kind: kind, database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    @Test func aModelTheAgentDoesntOfferFailsTheStartAndStopsTheAgent() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening(models: ["opus", "sonnet"]), name: "Claude")
        try await expectStartFails(profile: profile, model: "haiku", with: .modelUnavailable(model: "haiku", profile: "Claude"))
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func aModelForAnAgentWithNoModelOptionFailsTheStart() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening(), name: "Claude")
        try await expectStartFails(profile: profile, model: "opus", with: .modelUnavailable(model: "opus", profile: "Claude"))
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func aModelTheAgentRefusesFailsTheStartWithItsMessageStopsTheAgentAndDisconnectsTheProfile() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.opening(models: ["opus", "sonnet"]) + FakeAgent.setModel("sonnet", refusing: true),
            name: "Claude"
        )
        let config = try await expectStartFails(profile: profile, model: "sonnet", with: .modelRefused(
            model: "sonnet",
            reason: "The agent refused to set the Session's model: Unknown model",
            stderrTail: ""
        ))
        #expect(config.agentProfiles.first?.connection == .disconnected(.refusedModel))
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func anAgentThatDiesSettingTheModelFailsTheStartWithItsStderrTailAndKeepsTheProfile() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening(models: ["opus", "sonnet"]) + [
            FakeAgent.expectSetModel("sonnet"),
            ["exit": ["status": 1, "stderr": "Error: Invalid API key · Please run /login"]],
        ])
        let config = try await expectStartFails(profile: profile, model: "sonnet", with: .modelRefused(
            model: "sonnet",
            reason: "The agent exited before setting the Session's model.",
            stderrTail: "Error: Invalid API key · Please run /login"
        ))
        #expect(config.agentProfiles == [profile])
    }

    /// A model chosen in Settings after the Session started is the one it reopens on, through the option
    /// the reopening answer names, before the Turn's prompt.
    @Test func aSessionReopenedWithResumeIsPutOnThePhasesModelAsSettingsHasItNow() async throws {
        try await reopenAfterRestart(
            reopening: FakeAgent.resuming(models: ["opus", "sonnet"], modelOptionID: "model-2")
                + FakeAgent.setModel("sonnet", optionID: "model-2")
        ) { $0.chooseModel("sonnet", for: .phase(.design)) }
    }

    @Test func aSessionReopenedWithLoadIsPutOnThePhasesModelAsSettingsHasItNow() async throws {
        try await reopenAfterRestart(
            reopening: FakeAgent.loading(models: ["opus", "sonnet"], modelOptionID: "model-2")
                + FakeAgent.setModel("sonnet", optionID: "model-2")
        ) { $0.chooseModel("sonnet", for: .phase(.design)) }
    }

    /// The Phase now runs on another profile, whose model, Effort and Fast mode the Session's agent
    /// mustn't be sent:
    /// it reopens on its defaults, with no `set_config_option` where the script expects the prompt.
    @Test func aSessionWhosePhaseIsNowOnAnotherProfileReopensOnTheAgentsDefault() async throws {
        let other = {
            var other = AgentProfile(name: "Codex", command: "/nonexistent/agent")
            other.recordConnect(of: other.launch, result: .passed(models: .empty))
            return other
        }()
        try await reopenAfterRestart(
            reopening: FakeAgent.resuming(models: ["opus", "sonnet"]),
            otherProfiles: [other]
        ) {
            $0.chooseAgentProfile(other.id, for: .phase(.design))
            $0.chooseModel("gpt-6-luna", for: .phase(.design))
            $0.chooseEffort("xhigh", for: .phase(.design))
            $0.chooseFastMode("on", for: .phase(.design))
        }
    }

    /// A Session started on a model, whose Phase has since gone back to "Agent default", reopens with no
    /// `set_config_option`.
    @Test func aSessionWhosePhaseIsBackOnTheAgentDefaultSetsNoModelOnReopen() async throws {
        try await reopenAfterRestart(
            startingOn: "sonnet",
            reopening: FakeAgent.resuming(models: ["opus", "sonnet"])
        ) { $0.chooseModel(nil, for: .phase(.design)) }
    }

    @Test func aModelTheAgentRefusesOnReopenFailsTheTurnAndStopsTheAgent() async throws {
        let profile = try await reopenAfterRestart(
            reopening: FakeAgent.resuming(models: ["opus", "sonnet"]) + FakeAgent.setModel("sonnet", refusing: true),
            failingWith: .modelRefused(
                model: "sonnet",
                reason: "The agent refused to set the Session's model: Unknown model",
                stderrTail: ""
            )
        ) { $0.chooseModel("sonnet", for: .phase(.design)) }
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func aModelTheAgentNoLongerOffersOnReopenFailsTheTurnAndStopsTheAgent() async throws {
        let profile = try await reopenAfterRestart(
            reopening: FakeAgent.resuming(models: ["opus"]),
            failingWith: .modelUnavailable(model: "sonnet", profile: "Fake")
        ) { $0.chooseModel("sonnet", for: .phase(.design)) }
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    /// A model chosen in Settings while a Chat's agent is running waits for its next process: the running
    /// one's next Turn gets no `set_config_option`, which the script, expecting the prompt, would fail on.
    @Test func aRunningAgentIsntPutOnAModelChosenBetweenItsTurns() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening(models: ["opus", "sonnet"]) + [
            FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn(),
            FakeAgent.expectPrompt("again"), FakeAgent.endTurn(),
        ])
        let config = LockIsolated(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)]))
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let sessionID = UUID()

        try await withDependencies {
            $0.appConfigClient.load = { config.value }
        } operation: {
            _ = try await client.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            config.withValue { $0.chooseModel("sonnet", for: .phase(.design)) }
            _ = try await client.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            #expect(try FakeAgent.processIDs(of: profile).count == 1)
            await client.closeSession(Session.ID(rawValue: sessionID))
        }

        let turns = try await database.read { db in try TurnRow.fetchAll(db) }
        #expect(turns.count == 2)
        #expect(turns.allSatisfy { !$0.isError })
    }

    @Test func aModelUnavailableErrorTellsTheUserHowToRecover() {
        #expect(AgentError.modelUnavailable(model: "sonnet", profile: "Claude").localizedDescription.hasSuffix(
            "Update the profile's connection to refresh its models, or pick another in Settings."
        ))
    }

    /// A refused model is no sign the agent doesn't offer it, so its error gives the agent's own reason
    /// and stderr instead of the advice to refresh the profile's models.
    @Test func aModelRefusedErrorGivesTheAgentsReasonAndStderr() {
        let error = AgentError.modelRefused(
            model: "claude-fable-5-1[1m]",
            reason: "The agent refused to set the Session's model: This model requires usage credits",
            stderrTail: "402 Payment Required\n"
        )
        #expect(error.localizedDescription == """
            The agent didn't put the Session on the model “claude-fable-5-1[1m]”: The agent refused to set the Session's model: This model requires usage credits
            402 Payment Required
            """)
    }

    // MARK: Effort

    /// A `model` option offering opus and sonnet, on `model`, and an Effort option offering `efforts`.
    private func modelAndEffort(on model: String, efforts: [String]) -> JSONValue {
        [
            FakeAgent.selectOption(id: "model", category: "model", values: ["opus", "sonnet"], current: model),
            FakeAgent.selectOption(id: "effort", category: "thought_level", values: efforts),
        ]
    }

    /// The Effort follows the model, checked against the agent's answer putting the Session on the model —
    /// which offers a value `session/new`'s didn't — and is set before the first prompt.
    @Test func aNewSessionIsPutOnItsPhasesModelThenItsEffortBeforeItsFirstPrompt() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelAndEffort(on: "opus", efforts: ["low", "high"]))
                + FakeAgent.setModel("sonnet", configOptions: modelAndEffort(on: "sonnet", efforts: ["low", "high", "max"]))
                + FakeAgent.setEffort("max")
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(
            agentProfiles: [profile],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: profile.id, model: "sonnet", effort: "max")]
        )) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    /// On the agent's default model, the Effort is checked against `session/new`'s answer and set alone.
    @Test func anEffortOnTheAgentDefaultModelIsSetAlone() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelAndEffort(on: "opus", efforts: ["low", "high"]))
                + FakeAgent.setEffort("low")
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(
            agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id, effort: "low")]
        )) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    /// `session/new` offered the Effort, but the model the Session was then put on doesn't: the latest
    /// answer is the one that counts.
    @Test func anEffortTheModelDoesntOfferFailsTheStartAndStopsTheAgent() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelAndEffort(on: "opus", efforts: ["low", "high", "max"]))
                + FakeAgent.setModel("sonnet", configOptions: modelAndEffort(on: "sonnet", efforts: ["low", "high"])),
            name: "Claude"
        )
        try await expectStartFails(
            profile: profile, model: "sonnet", effort: "max", with: .effortUnavailable(effort: "max", profile: "Claude")
        )
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func anEffortTheAgentRefusesFailsTheStartWithItsMessageStopsTheAgentAndDisconnectsTheProfile() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelAndEffort(on: "opus", efforts: ["low", "high"]))
                + FakeAgent.setEffort("high", refusing: true),
            name: "Claude"
        )
        let config = try await expectStartFails(profile: profile, effort: "high", with: .effortRefused(
            effort: "high",
            reason: "The agent refused to set the Session's Effort: Unknown effort",
            stderrTail: ""
        ))
        #expect(config.agentProfiles.first?.connection == .disconnected(.refusedEffort))
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func anAgentThatDiesSettingTheEffortFailsTheStartWithItsStderrTailAndKeepsTheProfile() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelAndEffort(on: "opus", efforts: ["low", "high"]))
                + [
                    FakeAgent.expectSetConfigOption("effort", to: "high"),
                    ["exit": ["status": 1, "stderr": "Error: Invalid API key · Please run /login"]],
                ]
        )
        let config = try await expectStartFails(profile: profile, effort: "high", with: .effortRefused(
            effort: "high",
            reason: "The agent exited before setting the Session's Effort.",
            stderrTail: "Error: Invalid API key · Please run /login"
        ))
        #expect(config.agentProfiles == [profile])
    }

    /// An Effort chosen in Settings after the Session started is sent on reopen, after the model, while
    /// the Phase is still on the Session's profile.
    @Test func aSessionReopenedIsPutOnThePhasesModelThenEffortAsSettingsHasThemNow() async throws {
        try await reopenAfterRestart(
            reopening: FakeAgent.resuming(configOptions: modelAndEffort(on: "opus", efforts: ["low", "high"]))
                + FakeAgent.setModel("sonnet", configOptions: modelAndEffort(on: "sonnet", efforts: ["low", "high"]))
                + FakeAgent.setEffort("high")
        ) {
            $0.chooseModel("sonnet", for: .phase(.design))
            $0.chooseEffort("high", for: .phase(.design))
        }
    }

    @Test func anEffortTheAgentNoLongerOffersOnReopenFailsTheTurnAndStopsTheAgent() async throws {
        let profile = try await reopenAfterRestart(
            reopening: FakeAgent.resuming(configOptions: modelAndEffort(on: "opus", efforts: ["low"])),
            failingWith: .effortUnavailable(effort: "high", profile: "Fake")
        ) { $0.chooseEffort("high", for: .phase(.design)) }
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func anEffortUnavailableErrorTellsTheUserHowToRecover() {
        #expect(AgentError.effortUnavailable(effort: "max", profile: "Claude").localizedDescription.hasSuffix(
            "Update the profile's connection to refresh its options, or pick another in Settings."
        ))
    }

    @Test func anEffortRefusedErrorGivesTheAgentsReasonAndStderr() {
        let error = AgentError.effortRefused(
            effort: "max",
            reason: "The agent refused to set the Session's Effort: Not on this plan",
            stderrTail: "403 Forbidden\n"
        )
        #expect(error.localizedDescription == """
            The agent didn't set the Session's Effort to “max”: The agent refused to set the Session's Effort: Not on this plan
            403 Forbidden
            """)
    }

    // MARK: Fast mode

    /// A `model` option offering opus and sonnet, on `model`, an Effort option offering low and high, and
    /// a Fast mode option offering `fastModes`, when given.
    private func modelEffortAndFastMode(on model: String, fastModes: [String]?) -> JSONValue {
        var options: [JSONValue] = [
            FakeAgent.selectOption(id: "model", category: "model", values: ["opus", "sonnet"], current: model),
            FakeAgent.selectOption(id: "effort", category: "thought_level", values: ["low", "high"]),
        ]
        if let fastModes {
            options.append(FakeAgent.selectOption(id: "fast", category: "model_config", values: fastModes))
        }
        return .array(options)
    }

    /// Fast mode follows the Effort, checked against the agent's answer setting it — which offers Fast
    /// mode where the earlier answers didn't — and is set before the first prompt.
    @Test func aNewSessionIsPutOnItsPhasesModelThenEffortThenFastModeBeforeItsFirstPrompt() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelEffortAndFastMode(on: "opus", fastModes: nil))
                + FakeAgent.setModel("sonnet", configOptions: modelEffortAndFastMode(on: "sonnet", fastModes: nil))
                + FakeAgent.setEffort("high", configOptions: modelEffortAndFastMode(on: "sonnet", fastModes: ["on", "off"]))
                + FakeAgent.setFastMode("on")
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(
            agentProfiles: [profile],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: profile.id, model: "sonnet", effort: "high", fastMode: "on")]
        )) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    @Test func aFastModeOnTheAgentDefaultsIsSetAlone() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelEffortAndFastMode(on: "opus", fastModes: ["on", "off"]))
                + FakeAgent.setFastMode("off")
                + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(AppConfig(
            agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id, fastMode: "off")]
        )) {
            let session = try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            await client.closeSession(session.id)
        }

        let turn = try #require(try await database.read { db in try TurnRow.fetchOne(db) })
        #expect(!turn.isError)
    }

    /// `session/new` offered Fast mode, but the model the Session was then put on doesn't: the latest
    /// answer is the one that counts.
    @Test func aFastModeTheModelDoesntOfferFailsTheStartAndStopsTheAgent() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelEffortAndFastMode(on: "opus", fastModes: ["on", "off"]))
                + FakeAgent.setModel("sonnet", configOptions: modelEffortAndFastMode(on: "sonnet", fastModes: nil)),
            name: "Claude"
        )
        try await expectStartFails(
            profile: profile, model: "sonnet", fastMode: "on", with: .fastModeUnavailable(fastMode: "on", profile: "Claude")
        )
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func aFastModeTheAgentRefusesFailsTheStartWithItsMessageStopsTheAgentAndDisconnectsTheProfile() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelEffortAndFastMode(on: "opus", fastModes: ["on", "off"]))
                + FakeAgent.setFastMode("on", refusing: true),
            name: "Claude"
        )
        let config = try await expectStartFails(profile: profile, fastMode: "on", with: .fastModeRefused(
            fastMode: "on",
            reason: "The agent refused to set the Session's Fast mode: Fast mode unavailable",
            stderrTail: ""
        ))
        #expect(config.agentProfiles.first?.connection == .disconnected(.refusedFastMode))
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func anAgentThatDiesSettingFastModeFailsTheStartWithItsStderrTailAndKeepsTheProfile() async throws {
        let profile = try FakeAgent.profile(
            FakeAgent.initialize()
                + FakeAgent.newSession(configOptions: modelEffortAndFastMode(on: "opus", fastModes: ["on", "off"]))
                + [
                    FakeAgent.expectSetConfigOption("fast", to: "on"),
                    ["exit": ["status": 1, "stderr": "Error: Invalid API key · Please run /login"]],
                ]
        )
        let config = try await expectStartFails(profile: profile, fastMode: "on", with: .fastModeRefused(
            fastMode: "on",
            reason: "The agent exited before setting the Session's Fast mode.",
            stderrTail: "Error: Invalid API key · Please run /login"
        ))
        #expect(config.agentProfiles == [profile])
    }

    /// A Fast mode chosen in Settings after the Session started is sent on reopen, after the model and
    /// Effort, while the Phase is still on the Session's profile.
    @Test func aSessionReopenedIsPutOnThePhasesModelEffortThenFastModeAsSettingsHasThemNow() async throws {
        try await reopenAfterRestart(
            reopening: FakeAgent.resuming(configOptions: modelEffortAndFastMode(on: "opus", fastModes: ["on", "off"]))
                + FakeAgent.setModel("sonnet", configOptions: modelEffortAndFastMode(on: "sonnet", fastModes: ["on", "off"]))
                + FakeAgent.setEffort("high", configOptions: modelEffortAndFastMode(on: "sonnet", fastModes: ["on", "off"]))
                + FakeAgent.setFastMode("on")
        ) {
            $0.chooseModel("sonnet", for: .phase(.design))
            $0.chooseEffort("high", for: .phase(.design))
            $0.chooseFastMode("on", for: .phase(.design))
        }
    }

    @Test func aFastModeTheAgentNoLongerOffersOnReopenFailsTheTurnAndStopsTheAgent() async throws {
        let profile = try await reopenAfterRestart(
            reopening: FakeAgent.resuming(configOptions: modelEffortAndFastMode(on: "opus", fastModes: nil)),
            failingWith: .fastModeUnavailable(fastMode: "on", profile: "Fake")
        ) { $0.chooseFastMode("on", for: .phase(.design)) }
        #expect(!FakeAgent.isRunning(try FakeAgent.processID(of: profile)))
    }

    @Test func aFastModeUnavailableErrorTellsTheUserHowToRecover() {
        #expect(AgentError.fastModeUnavailable(fastMode: "on", profile: "Claude").localizedDescription.hasSuffix(
            "Update the profile's connection to refresh its options, or pick another in Settings."
        ))
    }

    @Test func aFastModeRefusedErrorGivesTheAgentsReasonAndStderr() {
        let error = AgentError.fastModeRefused(
            fastMode: "on",
            reason: "The agent refused to set the Session's Fast mode: Not on this plan",
            stderrTail: "403 Forbidden\n"
        )
        #expect(error.localizedDescription == """
            The agent didn't set the Session's Fast mode to “on”: The agent refused to set the Session's Fast mode: Not on this plan
            403 Forbidden
            """)
    }

    // MARK: Session start failures

    @Test func aHandshakeFailureFailsWithTheReasonAndTheStderrTail() async throws {
        try await expectStartFails(
            profile: FakeAgent.profile(fixture: "profile-connect-crash"),
            with: .handshakeFailed(
                reason: "The agent exited before completing the handshake.",
                stderrTail: "Starting adapter\nError: Cannot find module '@anthropic-ai/claude-agent-sdk'"
            )
        )
    }

    @Test func aRefusedHandshakeFailsWithTheAgentsMessage() async throws {
        try await expectStartFails(
            profile: FakeAgent.profile(fixture: "profile-connect-refused"),
            with: .handshakeFailed(reason: "The agent refused the handshake: Config file is invalid", stderrTail: "")
        )
    }

    @Test func anAgentMissingCapabilitiesFailsNamingThem() async throws {
        try await expectStartFails(
            profile: FakeAgent.profile(fixture: "profile-connect-no-capabilities"),
            with: .missingCapabilities([.sessionResumeOrLoad])
        )
    }

    @Test func anAgentRefusingTheSessionFailsWithItsMessage() async throws {
        try await expectStartFails(
            profile: FakeAgent.profile(FakeAgent.initialize() + [
                ["expectRequest": ["method": "session/new"]],
                ["respond": ["to": "session/new", "error": ["code": -32000, "message": "Authentication required"]]],
            ]),
            with: .sessionNotCreated(reason: "The agent refused to open the Session: Authentication required", stderrTail: "")
        )
    }

    @Test func aMissingCommandIsReported() async throws {
        var profile = AgentProfile(name: "Missing", command: "/nonexistent/agent")
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))
        try await expectStartFails(profile: profile, with: .commandNotFound(command: "/nonexistent/agent"))
    }

    @Test func aNonExecutableCommandIsReported() async throws {
        let file = try #require(Bundle.module.url(forResource: "profile-connect-passes", withExtension: "json", subdirectory: "Fixtures/ACP"))
        var profile = AgentProfile(name: "Not a program", command: file.path)
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))
        try await expectStartFails(profile: profile, with: .commandNotExecutable(path: file.path))
    }

    @Test func aDisconnectedProfileCantStartASession() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening(), name: "Unproven", connected: false)
        try await expectStartFails(profile: profile, with: .agentProfileDisconnected(name: "Unproven"))
        #expect(AgentError.agentProfileDisconnected(name: "Unproven").localizedDescription
            == "The Agent profile “Unproven” is disconnected. Connect it in Settings › Agents.")
    }

    @Test func aPhaseWithoutAProfileCantStartASession() async throws {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }

        await withConfig(AppConfig()) {
            await expect(throws: AgentError.agentNotConfigured(phase: .design)) {
                try await LiveAgentClient().start(startRequest(database: database, workflowID: workflowID))
            }
        }
    }

    @Test func anUnreadableInputFailsBeforeAnyRow() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening())
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let missing = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            do {
                _ = try await LiveAgentClient().start(StartRequest(
                    prompt: "hello",
                    worktree: FileManager.default.temporaryDirectory,
                    mode: .write,
                    inputs: InputBundle(root: missing, relativePaths: ["file.txt"]),
                    database: database,
                    workflowID: workflowID,
                    kind: .design
                ))
                Issue.record("Expected AgentError.inputUnreadable")
            } catch AgentError.inputUnreadable(let url, _) {
                #expect(url == missing)
            }
        }
        #expect(try await database.read { db in try SessionRow.fetchCount(db) } == 0)
    }

    // MARK: Concurrency

    @Test func aSecondConcurrentTurnOnTheSameSessionIsRejectedAsBusy() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("first", preamble: true), FakeAgent.hang])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        let sessionID = UUID()

        let first = Task {
            try await withConfig(config, clock: ImmediateClock()) {
                try await client.start(startRequest(prompt: "first", sessionID: sessionID, database: database, workflowID: workflowID))
            }
        }
        try await eventually { try database.read { db in try TurnRow.fetchCount(db) } == 1 }

        let session = Session(id: Session.ID(rawValue: sessionID), worktree: root, mode: .write, kind: .design)
        await expect(throws: AgentError.sessionBusy(id: session.id)) {
            try await client.send(sendRequest(prompt: "second", session: session, database: database))
        }

        first.cancel()
        await expect(throws: AgentError.cancelled) { try await first.value }
    }

    /// The busy stream is the same state the busy refusal reads, so a surface can lock its composer
    /// exactly while a send would be refused: the Session shows from its Turn's start until it ends.
    @Test func busySessionsReportsTheSessionWhileItsTurnRuns() async throws {
        let profile = try FakeAgent.profile(FakeAgent.opening() + [FakeAgent.expectPrompt("first", preamble: true), FakeAgent.hang])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])
        let sessionID = Session.ID(rawValue: UUID())
        let seen = LockIsolated<[Set<Session.ID>]>([])

        let observer = Task {
            for await busy in client.busySessions() { seen.withValue { $0.append(busy) } }
        }
        defer { observer.cancel() }
        try await eventually { seen.value == [[]] }

        let first = Task {
            try await withConfig(config, clock: ImmediateClock()) {
                try await client.start(startRequest(prompt: "first", sessionID: sessionID.rawValue, database: database, workflowID: workflowID))
            }
        }
        try await eventually { seen.value.last == [sessionID] }

        first.cancel()
        await expect(throws: AgentError.cancelled) { try await first.value }
        try await eventually { seen.value.last == [] }
        #expect(seen.value == [[], [sessionID], []])
    }

    @Test func differentSessionsRunTheirTurnsAtTheSameTime() async throws {
        let script = FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()]
        let first = try FakeAgent.profile(script)
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()
        let config = AppConfig(agentProfiles: [first], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: first.id)])

        try await withConfig(config) {
            async let one = client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            async let two = client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
            let (session1, session2) = try await (one, two)
            #expect(session1.id != session2.id)
            await client.closeSession(session1.id)
            await client.closeSession(session2.id)
        }
        #expect(try await database.read { db in try SessionRow.fetchCount(db) } == 2)
    }

    // MARK: Helpers

    private struct TranscriptRows {
        var turn: TurnRow
        var messageRuns: [MessageRunRow]
        var toolCalls: [ToolCallRow]
        var plans: [PlanRow]
        var updates: [SessionUpdateRow]
    }

    /// Runs one Turn in which the agent sends `updates` before ending it, and reads back what the
    /// Transcript recorded.
    private func transcript(of updates: [JSONValue]) async throws -> TranscriptRows {
        let profile = try FakeAgent.profile(
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true)] + updates + [FakeAgent.endTurn()]
        )
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        let session = try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            try await client.start(startRequest(prompt: "hello", database: database, workflowID: workflowID))
        }
        await client.closeSession(session.id)

        return try await database.read { db in
            TranscriptRows(
                turn: try #require(try TurnRow.fetchOne(db)),
                messageRuns: try MessageRunRow.order(by: \.position).fetchAll(db),
                toolCalls: try ToolCallRow.order(by: \.position).fetchAll(db),
                plans: try PlanRow.fetchAll(db),
                updates: try SessionUpdateRow.order(by: \.sequence).fetchAll(db)
            )
        }
    }

    /// Starts a Session on one client and closes it, then sends its next Turn from a new client that
    /// knows the Session only by its row, as after an app restart. The second start of the agent plays
    /// `reopening` before the Turn.
    private func reconnectAfterRestart(reopening: [JSONValue]) async throws {
        let profile = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.messageChunk("Hi"), FakeAgent.endTurn()],
            reopening + [FakeAgent.expectPrompt("again"), FakeAgent.messageChunk("Again"), FakeAgent.endTurn()],
        ])
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()

        try await withConfig(AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)])) {
            let first = LiveAgentClient()
            _ = try await first.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            await first.closeSession(Session.ID(rawValue: sessionID))

            let restarted = LiveAgentClient()
            let session = try await restarted.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database))
            #expect(session.id.rawValue == sessionID)
            await restarted.closeSession(session.id)
        }

        let turns = try await database.read { db in try TurnRow.order(by: \.userPrompt).fetchAll(db) }
        #expect(turns.map(\.finalAnswer) == ["Again", "Hi"])
        #expect(turns.allSatisfy { !$0.isError })
    }

    /// Starts a Design Session on the fake agent, offering two models, on `startingOn` — the agent's
    /// default when `nil` — and closes it. Then `settings` changes the app's configuration, beside
    /// `otherProfiles`, and the Session's next Turn is sent from a new client, as after an app restart: the
    /// second start of the agent plays `reopening` before the Turn. With `failingWith`, that Turn is
    /// expected to fail with it before reaching the agent; otherwise both Turns are expected to succeed.
    /// Returns the Session's profile.
    @discardableResult
    private func reopenAfterRestart(
        startingOn model: String? = nil,
        reopening: [JSONValue],
        otherProfiles: [AgentProfile] = [],
        failingWith error: AgentError? = nil,
        settings: @escaping @Sendable (inout AppConfig) -> Void
    ) async throws -> AgentProfile {
        let opening = FakeAgent.opening(models: ["opus", "sonnet"]) + (model.map { FakeAgent.setModel($0) } ?? [])
        let profile = try FakeAgent.profile(launches: [
            opening + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.endTurn()],
            reopening + (error == nil ? [FakeAgent.expectPrompt("again"), FakeAgent.endTurn()] : []),
        ])
        let config = LockIsolated(AppConfig(
            agentProfiles: [profile] + otherProfiles,
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: profile.id, model: model)]
        ))
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = UUID()

        try await withDependencies {
            $0.appConfigClient.load = { config.value }
        } operation: {
            let first = LiveAgentClient()
            _ = try await first.start(startRequest(prompt: "hello", sessionID: sessionID, database: database, workflowID: workflowID))
            await first.closeSession(Session.ID(rawValue: sessionID))
            config.withValue(settings)

            let restarted = LiveAgentClient()
            let send = { try await restarted.send(sendRequest(prompt: "again", session: reopened(sessionID), database: database)) }
            if let error {
                await expect(throws: error, send)
            } else {
                _ = try await send()
            }
            await restarted.closeSession(Session.ID(rawValue: sessionID))
        }

        let turns = try await database.read { db in try TurnRow.fetchAll(db) }
        #expect(turns.count == (error == nil ? 2 : 1))
        #expect(turns.allSatisfy { !$0.isError })
        return profile
    }

    /// The Session `id` as a surface rebuilds it from its row.
    private func reopened(_ id: UUID) -> Session {
        Session(id: Session.ID(rawValue: id), worktree: FileManager.default.temporaryDirectory, mode: .write, kind: .design)
    }

    /// Answers nothing, but makes the Turn it is given to attended, as a Chat's handler does.
    private static let answering: QuestionHandler = { _ in .cancelled }

    /// A first Turn as its surface would send it: attended when `attended` says so, and otherwise when
    /// `kind` is — a Chat's Turns are, a behind-the-scenes run's aren't.
    private func startRequest(
        prompt: String = "hello",
        origin: TurnOrigin = .user,
        mode: AgentMode = .write,
        kind: SessionKind = .design,
        attended: Bool? = nil,
        sessionID: UUID? = nil,
        database: any DatabaseWriter,
        workflowID: UUID
    ) -> StartRequest {
        StartRequest(
            prompt: prompt,
            origin: origin,
            worktree: FileManager.default.temporaryDirectory,
            mode: mode,
            database: database,
            workflowID: workflowID,
            kind: kind,
            sessionID: sessionID,
            onQuestion: (attended ?? kind.isAttended) ? Self.answering : nil
        )
    }

    /// A later Turn as its surface would send it, attended as ``startRequest`` resolves it.
    private func sendRequest(
        prompt: String,
        origin: TurnOrigin = .user,
        session: Session,
        attended: Bool? = nil,
        database: any DatabaseWriter,
        skill: SkillResource? = nil
    ) -> SendRequest {
        SendRequest(
            prompt: prompt,
            origin: origin,
            session: session,
            database: database,
            skill: skill,
            onQuestion: (attended ?? session.kind.isAttended) ? Self.answering : nil
        )
    }

    /// The text of every message run, in order.
    private func messageRuns(in database: any DatabaseWriter) throws -> [String] {
        try database.read { db in try MessageRunRow.order(by: \.position).fetchAll(db) }.map(\.text)
    }

    /// Advances `clock` by `step` until `condition` holds, giving whatever was waiting on it a moment of
    /// real time to react after each step, and returns how far it advanced.
    private func advance(
        _ clock: TestClock<Duration>,
        by step: Duration,
        until condition: () throws -> Bool
    ) async throws -> Duration {
        let start = clock.now
        for _ in 0..<500 {
            if try condition() { return start.duration(to: clock.now) }
            await clock.advance(by: step)
            try await Task.sleep(for: .milliseconds(10))
        }
        Issue.record("Condition never held")
        throw CancellationError()
    }

    /// Runs `body` with `config` as the app's configuration, and `clock`, if given, timing idle Chats and
    /// stopped Turns.
    private func withConfig<T: Sendable>(
        _ config: AppConfig,
        clock: (any Clock<Duration>)? = nil,
        _ body: () async throws -> T
    ) async rethrows -> T {
        try await withDependencies {
            $0.appConfigClient.load = { config }
            if let clock { $0.continuousClock = clock }
        } operation: {
            try await body()
        }
    }

    /// Expects a Design Session on `profile`, and `model`, `effort` and `fastMode` when given, to fail to
    /// start with `error`, leaving no Session row. Returns the app config as the failed start left it.
    @discardableResult
    private func expectStartFails(
        profile: AgentProfile,
        model: String? = nil,
        effort: String? = nil,
        fastMode: String? = nil,
        with error: AgentError
    ) async throws -> AppConfig {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let config = LockIsolated(AppConfig(
            agentProfiles: [profile],
            usesAllPhasesAgentChoice: false,
            phaseAgentChoices: [.design: .init(profile: profile.id, model: model, effort: effort, fastMode: fastMode)]
        ))

        await withDependencies {
            $0.appConfigClient.load = { config.value }
            $0.appConfigClient.save = { config.setValue($0) }
        } operation: {
            await expect(throws: error) {
                try await LiveAgentClient().start(startRequest(database: database, workflowID: workflowID))
            }
        }
        #expect(try await database.read { db in try SessionRow.fetchCount(db) } == 0)
        return config.value
    }

    /// Expects `body` to throw `expected`. `AgentError` isn't `Equatable` — some cases carry an `any
    /// Error` — so the cases these tests throw are compared by their description.
    private func expect(
        throws expected: AgentError,
        sourceLocation: SourceLocation = #_sourceLocation,
        _ body: () async throws -> some Any
    ) async {
        let error = await #expect(throws: AgentError.self, sourceLocation: sourceLocation) { _ = try await body() }
        #expect(error.map { String(describing: $0) } == String(describing: expected), sourceLocation: sourceLocation)
    }

    /// Polls `condition` until it holds, for up to five seconds.
    private func eventually(_ condition: () throws -> Bool) async throws {
        for _ in 0..<200 {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(25))
        }
        Issue.record("Condition never held")
        throw CancellationError()
    }
}
