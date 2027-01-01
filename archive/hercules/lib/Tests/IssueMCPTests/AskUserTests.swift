import Dependencies
import Foundation
import MCP
import SQLiteData
import Store
import Testing

@testable import Agent
@testable import IssueMCP

@Suite("AskUser")
struct AskUserTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private static let workflowID = UUID(1)
    private static let sessionID = UUID(2)

    // MARK: - The tool

    /// ADR 0014: `ask_user` rides the one `hercules` server, whose descriptor carries the Session's
    /// question channel beside the Store path and the ids.
    @Test func theToolsServerCarriesTheSessionsQuestionChannel() {
        let server = MCPServer.herculesTools(
            command: "/path/to/Hercules", databasePath: "/tmp/wf/workflow.sqlite",
            workflowID: Self.workflowID, sessionID: Self.sessionID, kind: .design,
            channelDirectory: URL(fileURLWithPath: "/tmp/session/questions", isDirectory: true)
        )

        #expect(server.name == "hercules")
        #expect(
            server.args == [
                "--mcp-server",
                "--db", "/tmp/wf/workflow.sqlite",
                "--workflow-id", Self.workflowID.uuidString,
                "--session-id", Self.sessionID.uuidString,
                "--question-channel", "/tmp/session/questions",
            ]
        )
    }

    // MARK: - The switch

    /// ADR 0012: `ask_user` is attached to every Session, so a Turn nobody is watching has it too. Its
    /// call is refused before anything is announced, so it can never block on an answer.
    @Test func askUserIsRefusedWhenSwitchedOff() async throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, askUserSwitchedOn: false)
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = await herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database,
            asker: QuestionAsker(channelDirectory: directory)
        )

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == toolNotAvailableText("ask_user"))
        #expect(try QuestionChannel(directory: directory).pendingCalls().isEmpty)
    }

    /// The switch goes off with the Turn it was on for: a call arriving after the attended Turn has
    /// finished has nobody left to answer it.
    @Test func askUserIsRefusedOnceItsTurnHasFinished() async throws {
        let database = try Self.makeDatabase()
        let turnID = try Self.startTurn(database, askUserSwitchedOn: true)
        let durationMs: Int? = 1_000
        try await database.write { db in
            try TurnRow.find(turnID).update { $0.durationMs = durationMs }.execute(db)
        }
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = await herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database,
            asker: QuestionAsker(channelDirectory: directory)
        )

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == toolNotAvailableText("ask_user"))
    }

    /// Switched on by an attended Turn, a call travels the Session's own channel to the app's handler and
    /// comes back with the answer it returns.
    @Test func askUserRoundTripsAnAnswerThroughTheSessionsChannelWhenSwitchedOn() async throws {
        let database = try Self.makeDatabase()
        // Fresh, since the Session's channel lives in the shared temporary directory.
        let sessionID = UUID()
        try Self.startTurn(database, sessionID: sessionID, askUserSwitchedOn: true)
        let directory = QuestionChannel.directory(forSession: Session.ID(rawValue: sessionID))
        defer { try? FileManager.default.removeItem(at: directory) }

        let serving = Task {
            try await QuestionChannel(directory: directory).serve { questions in
                .answered([QuestionAnswer(header: questions[0].header, selected: ["Yes"])])
            }
        }
        defer { serving.cancel() }

        let result = await herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            workflowID: Self.workflowID, sessionID: sessionID, database: database,
            asker: QuestionAsker(channelDirectory: directory)
        )

        #expect(result.isError == nil)
        #expect(try Self.text(of: result) == #"{"answers":[{"header":"Storage","selected":["Yes"]}]}"#)
    }

    /// Two Sessions asking at once, each through its own server: each question reaches only its own
    /// Session's handler, and each answer only its own call — even when both calls share a tool_use id.
    @Test func questionsFromTwoSessionsCantCrossChannels() async throws {
        let database = try Self.makeDatabase()
        // Fresh, since each Session's channel lives in the shared temporary directory.
        let (sessionID, other) = (UUID(), UUID())
        try Self.startTurn(database, sessionID: sessionID, askUserSwitchedOn: true)
        try Self.startTurn(database, sessionID: other, askUserSwitchedOn: true)
        let ours = QuestionChannel.directory(forSession: Session.ID(rawValue: sessionID))
        let theirs = QuestionChannel.directory(forSession: Session.ID(rawValue: other))
        defer {
            try? FileManager.default.removeItem(at: ours)
            try? FileManager.default.removeItem(at: theirs)
        }
        #expect(ours != theirs)

        let oursAsked = QuestionRecorder()
        let theirsAsked = QuestionRecorder()
        let servingOurs = Task {
            try await QuestionChannel(directory: ours).serve { questions in
                await oursAsked.record(questions)
                return .answered([QuestionAnswer(header: questions[0].header, selected: ["Yes"])])
            }
        }
        let servingTheirs = Task {
            try await QuestionChannel(directory: theirs).serve { questions in
                await theirsAsked.record(questions)
                return .answered([QuestionAnswer(header: questions[0].header, selected: ["No"])])
            }
        }
        defer {
            servingOurs.cancel()
            servingTheirs.cancel()
        }

        async let ourResult = herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            workflowID: Self.workflowID, sessionID: sessionID, database: database,
            asker: QuestionAsker(channelDirectory: ours)
        )
        async let theirResult = herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Sync", question: "Keep both?"),
            workflowID: Self.workflowID, sessionID: other, database: database,
            asker: QuestionAsker(channelDirectory: theirs)
        )

        #expect(try Self.text(of: await ourResult) == #"{"answers":[{"header":"Storage","selected":["Yes"]}]}"#)
        #expect(try Self.text(of: await theirResult) == #"{"answers":[{"header":"Sync","selected":["No"]}]}"#)
        #expect(await oursAsked.received.map { $0.map(\.header) } == [["Storage"]])
        #expect(await theirsAsked.received.map { $0.map(\.header) } == [["Sync"]])
    }

    /// A switch is one Session's: another Session's attended Turn leaves this one's `ask_user` off.
    @Test func askUserIsRefusedWhenOnlyAnotherSessionSwitchedItOn() async throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, askUserSwitchedOn: false)
        try Self.startTurn(database, sessionID: UUID(3), askUserSwitchedOn: true)
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = await herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database,
            asker: QuestionAsker(channelDirectory: directory)
        )

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == toolNotAvailableText("ask_user"))
    }

    // MARK: - Argument decoding

    @Test func decodesArgumentsFromMCPValues() throws {
        let arguments = try AskUserArguments(mcpArguments: [
            "questions": .array([
                .object([
                    "header": .string("Storage"),
                    "question": .string("How should offline notes be stored?"),
                    "multiSelect": .bool(false),
                    "options": .array([
                        .object([
                            "label": .string("Use SQLite"),
                            "description": .string("A real database, migrations and all"),
                        ]),
                        .object([
                            "label": .string("Use a flat file"),
                            "description": .string("One JSON blob, rewritten on save"),
                        ]),
                    ]),
                ])
            ])
        ])

        #expect(
            arguments == AskUserArguments(questions: [
                Question(
                    header: "Storage",
                    question: "How should offline notes be stored?",
                    options: [
                        Question.Option(label: "Use SQLite", description: "A real database, migrations and all"),
                        Question.Option(label: "Use a flat file", description: "One JSON blob, rewritten on save"),
                    ]
                )
            ])
        )
    }

    /// A model that leaves out the boolean, or that asks an open question with nothing on offer, is
    /// still asking a question. Neither is worth refusing the call over.
    @Test func decodesAQuestionWithoutMultiSelectOrOptions() throws {
        let arguments = try AskUserArguments(mcpArguments: [
            "questions": .array([
                .object([
                    "header": .string("Naming"),
                    "question": .string("What should the module be called?"),
                ])
            ])
        ])

        #expect(arguments.questions == [Question(header: "Naming", question: "What should the module be called?")])
    }

    @Test func malformedArgumentsThrow() {
        // Missing the required `questions` field.
        #expect(throws: (any Error).self) {
            try AskUserArguments(mcpArguments: [:])
        }
        // Wrong type for `questions`.
        #expect(throws: (any Error).self) {
            try AskUserArguments(mcpArguments: ["questions": .string("ask me something")])
        }
        // A question missing the fields that carry its meaning.
        #expect(throws: (any Error).self) {
            try AskUserArguments(mcpArguments: ["questions": .array([.object(["header": .string("Storage")])])])
        }
        // No arguments at all.
        #expect(throws: (any Error).self) {
            try AskUserArguments(mcpArguments: nil)
        }
    }

    /// A malformed call comes back as a tool error the model can read and retry from, rather than as a
    /// failed request that would take the connection down with it.
    @Test func aMalformedCallIsAToolErrorRatherThanAFailure() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let result = await askUserCall(
            CallTool.Parameters(name: "ask_user", arguments: ["questions": .string("nope")]),
            asker: QuestionAsker(channelDirectory: directory)
        )

        #expect(result.isError == true)
        #expect(try Self.text(of: result).hasPrefix("ask_user failed:"))
        // Nothing was announced, so nobody is waiting on an answer to a call that never asked anything.
        #expect(!FileManager.default.fileExists(atPath: directory.path))
    }

    // MARK: - The result payload

    /// The shape the house rules promise the model, spelled out once: an entry per question, keyed by
    /// the `header` it authored, the picked labels verbatim, and the note it typed alongside them.
    @Test func serialisesTheAnswersPayload() throws {
        let text = try askUserPayloadText([
            QuestionAnswer(
                header: "Storage",
                selected: ["Use SQLite"],
                note: "but keep migrations in a separate file"
            )
        ])

        #expect(
            text == """
                {"answers":[{"header":"Storage",\
                "note":"but keep migrations in a separate file",\
                "selected":["Use SQLite"]}]}
                """
        )
    }

    /// A pure free-text answer — nothing picked, everything typed. The empty selection is the signal
    /// that there is no option to match against, so it is sent rather than omitted.
    @Test func aFreeTextAnswerHasAnEmptySelection() throws {
        let text = try askUserPayloadText([
            QuestionAnswer(header: "Storage", selected: [], note: "Postgres, actually")
        ])

        #expect(text == #"{"answers":[{"header":"Storage","note":"Postgres, actually","selected":[]}]}"#)
    }

    /// A pick with nothing typed alongside it carries no `note` at all, rather than an empty one that
    /// would read as a qualification the user never made.
    @Test func theNoteIsOmittedWhenEmpty() throws {
        #expect(
            try askUserPayloadText([QuestionAnswer(header: "Sync", selected: ["Keep both"])])
                == #"{"answers":[{"header":"Sync","selected":["Keep both"]}]}"#
        )
        #expect(
            try askUserPayloadText([QuestionAnswer(header: "Sync", selected: ["Keep both"], note: "")])
                == #"{"answers":[{"header":"Sync","selected":["Keep both"]}]}"#
        )
    }

    @Test func multiSelectAndSeveralQuestionsSerialiseTogether() throws {
        let text = try askUserPayloadText([
            QuestionAnswer(header: "Storage", selected: ["Use SQLite"]),
            QuestionAnswer(header: "Sync", selected: ["Last write wins", "Keep both"], note: "start simple"),
        ])

        #expect(
            text == """
                {"answers":[{"header":"Storage","selected":["Use SQLite"]},\
                {"header":"Sync","note":"start simple","selected":["Last write wins","Keep both"]}]}
                """
        )
    }

    // MARK: - Cancellation

    /// Dismissing the question is reported as an error, not as a success carrying no answer: a
    /// well-behaved model reads "no answer, but fine" as permission to guess, which is the failure this
    /// tool exists to remove. The text says so in as many words.
    @Test func cancellationIsErrorFlaggedAndTellsTheAgentToStop() throws {
        let result = try askUserResult(for: .cancelled)

        #expect(result.isError == true)
        let text = try Self.text(of: result)
        #expect(text.contains("cancelled"))
        #expect(text.contains("Do not assume an answer"))
        #expect(text.contains("stop and wait for the next instruction"))
    }

    @Test func anAnsweredCallIsNotErrorFlagged() throws {
        let result = try askUserResult(
            for: .answered([QuestionAnswer(header: "Storage", selected: ["Use SQLite"])])
        )

        #expect(result.isError == nil)
        #expect(try Self.text(of: result) == #"{"answers":[{"header":"Storage","selected":["Use SQLite"]}]}"#)
    }

    // MARK: - Correlation

    /// The call is correlated by the Harness's own `tool_use.id`, which arrives in the `tools/call`
    /// params' `_meta` and matches the id in the streamed transcript exactly.
    @Test func theCallIsKeyedByTheHarnessesToolUseID() {
        let meta = Metadata(additionalFields: [
            "claudecode/toolUseId": .string("toolu_01ABC"),
            "progressToken": .int(3),
        ])

        #expect(askUserCallID(meta) == "toolu_01ABC")
    }

    /// Correlation only needs the two sides to agree on some string, so a caller that sends no `_meta`
    /// is still served — it forfeits the tie-back to the transcript row and nothing else.
    @Test func aCallWithoutAToolUseIDStillGetsAnID() {
        #expect(!askUserCallID(nil).isEmpty)
        #expect(askUserCallID(nil) != askUserCallID(nil))
    }

    // MARK: - The round trip

    /// The handler driven end to end against the channel, with the user's answer supplied as a value:
    /// the call announces itself, the app answers it, and the tool result is the payload the model was
    /// promised.
    @Test func aCallBlocksUntilAnsweredAndReturnsThePayload() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = QuestionChannel(directory: directory)

        let calling = Task {
            await askUserCall(
                Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
                asker: QuestionAsker(channelDirectory: directory)
            )
        }

        let pending = try await channel.nextCalls()
        #expect(pending.map(\.callID) == ["toolu_01"])
        #expect(pending.first?.questions.first?.header == "Storage")

        try channel.deliver(
            .answered([QuestionAnswer(header: "Storage", selected: ["Use SQLite"], note: "with migrations")]),
            to: "toolu_01"
        )

        let result = await calling.value
        #expect(result.isError == nil)
        #expect(
            try Self.text(of: result) == """
                {"answers":[{"header":"Storage","note":"with migrations","selected":["Use SQLite"]}]}
                """
        )
    }

    @Test func aDismissedCallReturnsTheCancellationResult() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = QuestionChannel(directory: directory)

        let calling = Task {
            await askUserCall(
                Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
                asker: QuestionAsker(channelDirectory: directory)
            )
        }
        _ = try await channel.nextCalls()

        try channel.deliver(.cancelled, to: "toolu_01")

        let result = await calling.value
        #expect(result.isError == true)
        #expect(try Self.text(of: result) == askUserCancelledText)
    }

    // MARK: - The wedge

    /// A second call arriving while the first is still waiting must be served, not swallowed. This is
    /// the sharpest hazard in the whole design and a silent one: the Harness abandons a call without
    /// telling the server, the model retries, and a handler that served one call at a time would leave
    /// the retry queued behind a call nobody is coming back for.
    ///
    /// Answering the second first is the point — it resolves on its own while the first stays exactly
    /// where it was.
    @Test func aSecondCallArrivingWhileOneIsPendingIsServed() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = QuestionChannel(directory: directory)
        let asker = QuestionAsker(channelDirectory: directory)

        let first = Task {
            await askUserCall(
                Self.parameters(callID: "toolu_first", header: "Storage", question: "SQLite or a file?"),
                asker: asker
            )
        }
        _ = try await channel.nextCalls()

        let second = Task {
            await askUserCall(
                Self.parameters(callID: "toolu_second", header: "Sync", question: "What wins on conflict?"),
                asker: asker
            )
        }
        try await Self.eventually { try channel.pendingCalls().count == 2 }

        try channel.deliver(.answered([QuestionAnswer(header: "Sync", selected: ["Keep both"])]), to: "toolu_second")
        #expect(try Self.text(of: await second.value) == #"{"answers":[{"header":"Sync","selected":["Keep both"]}]}"#)
        try await Self.eventually { try channel.pendingCalls().map(\.callID) == ["toolu_first"] }

        try channel.deliver(.answered([QuestionAnswer(header: "Storage", selected: ["Use SQLite"])]), to: "toolu_first")
        #expect(
            try Self.text(of: await first.value) == #"{"answers":[{"header":"Storage","selected":["Use SQLite"]}]}"#
        )
    }

    /// The same wedge one layer out, through a real `Server` over a paired in-memory transport — no
    /// subprocess, no stdio, but the SDK's own receive loop. The handler being concurrent is only half
    /// the guarantee; the other half is that the connection goes on being *read* while a call is
    /// blocked, so the second `tools/call` reaches a handler at all.
    @Test func aSecondToolCallIsReadWhileTheFirstIsBlocked() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = QuestionChannel(directory: directory)

        let database = try Self.makeDatabase()
        try Self.startTurn(database, askUserSwitchedOn: true)

        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let server = await makeHerculesMCPServer(
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database,
            channelDirectory: directory
        )
        try await server.start(transport: serverTransport)
        let client = Client(name: "AskUserTests", version: "1.0.0")
        try await client.connect(transport: clientTransport)
        defer {
            Task {
                await client.disconnect()
                await server.stop()
            }
        }

        #expect(try await client.listTools().tools.map(\.name).contains("ask_user"))

        let first = Task { () async throws -> (content: [Tool.Content], isError: Bool?) in
            try await client.callTool(
                name: "ask_user",
                arguments: Self.questionsArgument(header: "Storage", question: "SQLite or a file?"),
                meta: Metadata(additionalFields: ["claudecode/toolUseId": .string("toolu_first")])
            )
        }
        _ = try await channel.nextCalls()

        // Written to a connection whose reader is inside the first call. It has to be picked up anyway.
        let second = Task { () async throws -> (content: [Tool.Content], isError: Bool?) in
            try await client.callTool(
                name: "ask_user",
                arguments: Self.questionsArgument(header: "Sync", question: "What wins on conflict?"),
                meta: Metadata(additionalFields: ["claudecode/toolUseId": .string("toolu_second")])
            )
        }
        try await Self.eventually { try channel.pendingCalls().count == 2 }

        try channel.deliver(.answered([QuestionAnswer(header: "Sync", selected: ["Keep both"])]), to: "toolu_second")
        let secondResult = try await second.value
        #expect(secondResult.isError == nil)

        try channel.deliver(.answered([QuestionAnswer(header: "Storage", selected: ["Use SQLite"])]), to: "toolu_first")
        let firstResult = try await first.value
        #expect(firstResult.isError == nil)
    }

    // MARK: - One server (ADR 0014)

    /// An attended finalization Turn switches on both the artifact writer and `ask_user`. With one
    /// server serving both there is no second descriptor to drop: each call is answered.
    @Test func aTurnWithWriteArtifactAndAskUserOnCanCallBoth() async throws {
        let database = try Self.makeDatabase()
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let artifact = directory.appendingPathComponent("phases/design/summary.md")
        try Self.startTurn(database, switchedOn: .writeArtifact(artifact), askUserSwitchedOn: true)
        let channel = QuestionChannel(directory: directory)
        let asker = QuestionAsker(channelDirectory: directory)

        let asking = Task {
            await herculesServerCall(
                Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
                workflowID: Self.workflowID, sessionID: Self.sessionID, database: database, asker: asker
            )
        }
        try await Self.eventually { try channel.pendingCalls().map(\.callID) == ["toolu_01"] }
        try channel.deliver(.answered([QuestionAnswer(header: "Storage", selected: ["Yes"])]), to: "toolu_01")
        let asked = await asking.value
        #expect(asked.isError == nil)
        #expect(try Self.text(of: asked) == #"{"answers":[{"header":"Storage","selected":["Yes"]}]}"#)

        let written = await herculesServerCall(
            CallTool.Parameters(name: HerculesMCP.writeArtifactToolName, arguments: ["markdown": .string("# Design")]),
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database, asker: asker
        )
        #expect(written.isError != true)
        #expect(try String(contentsOf: artifact, encoding: .utf8) == "# Design")
    }

    /// The same two tools on a Turn that switches neither on: both are refused, and nothing is asked or
    /// written.
    @Test func aTurnWithNeitherSwitchedOnHasBothRefused() async throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, askUserSwitchedOn: false)
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let asker = QuestionAsker(channelDirectory: directory)

        let asked = await herculesServerCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database, asker: asker
        )
        let written = await herculesServerCall(
            CallTool.Parameters(name: HerculesMCP.writeArtifactToolName, arguments: ["markdown": .string("# Design")]),
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database, asker: asker
        )

        #expect(asked.isError == true)
        #expect(try Self.text(of: asked) == toolNotAvailableText("ask_user"))
        #expect(written.isError == true)
        #expect(try Self.text(of: written) == toolNotAvailableText("write_artifact"))
        #expect(try QuestionChannel(directory: directory).pendingCalls().isEmpty)
    }

    /// A question card can sit open for minutes. Through a real `Server` over a paired in-memory
    /// transport, another tool on the same connection is read and answered while `ask_user` is still
    /// blocked on the user — the one thing sharing a server with a blocking tool could break.
    @Test func anotherToolAnswersWhileAskUserIsBlocked() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let channel = QuestionChannel(directory: directory)

        let database = try Self.makeDatabase()
        try Self.startTurn(database, askUserSwitchedOn: true)

        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let server = await makeHerculesMCPServer(
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: database,
            channelDirectory: directory
        )
        try await server.start(transport: serverTransport)
        let client = Client(name: "AskUserTests", version: "1.0.0")
        try await client.connect(transport: clientTransport)
        defer {
            Task {
                await client.disconnect()
                await server.stop()
            }
        }

        let question = Task { () async throws -> (content: [Tool.Content], isError: Bool?) in
            try await client.callTool(
                name: "ask_user",
                arguments: Self.questionsArgument(header: "Storage", question: "SQLite or a file?"),
                meta: Metadata(additionalFields: ["claudecode/toolUseId": .string("toolu_question")])
            )
        }
        _ = try await channel.nextCalls()

        // Answered while the question is still on screen.
        let skill = try await client.callTool(name: HerculesMCP.loadSkillToolName, arguments: [:])
        #expect(skill.isError != true)
        #expect(try channel.pendingCalls().map(\.callID) == ["toolu_question"])

        try channel.deliver(
            .answered([QuestionAnswer(header: "Storage", selected: ["Use SQLite"])]), to: "toolu_question"
        )
        #expect(try await question.value.isError == nil)
    }

    // MARK: - The whole loop, in one process

    /// The one test that proves the feature end to end, and it spawns nothing: the tool handler on one
    /// side, the Agent's own side of the channel on the other, and the caller's handler where the app's
    /// card will be. A `tools/call` arrives; the handler is invoked with the decoded question; the
    /// answer it returns comes back as the tool's result.
    ///
    /// It has to be assembled by hand because there is no seam that covers it otherwise. The Agent's I/O
    /// tests substitute a shell script for the Harness, but the MCP child is a binary the *real* Harness
    /// spawns — under a fixture nothing ever spawns it. Both halves are ours, so they are put in a room
    /// together instead of each being tested against a stand-in that can agree with the wrong thing.
    @Test func aQuestionReachesTheHandlerAndItsAnswerComesBackAsTheToolResult() async throws {
        let directory = Self.temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        // The app's side: whatever it is asked, it answers as the user would from the card.
        let asked = QuestionRecorder()
        let serving = Task {
            try await QuestionChannel(directory: directory).serve { questions in
                await asked.record(questions)
                return .answered([
                    QuestionAnswer(
                        header: questions[0].header,
                        selected: [questions[0].options[0].label],
                        note: "but only for new notes"
                    )
                ])
            }
        }
        defer { serving.cancel() }

        // The child's side: the tool call the Harness would make, served by the real handler.
        let result = await askUserCall(
            Self.parameters(callID: "toolu_01", header: "Storage", question: "SQLite or a file?"),
            asker: QuestionAsker(channelDirectory: directory)
        )

        // The question arrived decoded, not as JSON to be picked apart.
        let received = try #require(await asked.received.first?.first)
        #expect(received.header == "Storage")
        #expect(received.question == "SQLite or a file?")
        #expect(received.options.map(\.label) == ["Yes", "No"])

        // And the answer the handler returned is the tool's result, the note kept apart from the label.
        #expect(result.isError == nil)
        #expect(
            try Self.text(of: result) == """
                {"answers":[{"header":"Storage","note":"but only for new notes","selected":["Yes"]}]}
                """
        )
    }

    // MARK: - Launch argument parsing

    /// The channel is a required operand of the one server (ADR 0014): without it `ask_user` has nowhere
    /// to announce a call, so the launch is refused rather than served without the tool.
    @Test func theQuestionChannelIsARequiredOperand() {
        let operands = [
            "--db", "/tmp/wf/workflow.sqlite",
            "--workflow-id", Self.workflowID.uuidString,
            "--session-id", Self.sessionID.uuidString,
        ]
        #expect(HerculesMCPLaunch.parse(["--mcp-server"] + operands) == nil)
        // Flag present but no following value.
        #expect(HerculesMCPLaunch.parse(["--mcp-server"] + operands + ["--question-channel"]) == nil)
        // The channel operand alone, without the subcommand, is not the server.
        #expect(HerculesMCPLaunch.parse(["/path/to/Hercules", "--question-channel", "/tmp/q"]) == nil)
        #expect(
            HerculesMCPLaunch.parse(["--mcp-server"] + operands + ["--question-channel", "/tmp/q"])
                == HerculesMCPLaunch.Configuration(
                    databasePath: "/tmp/wf/workflow.sqlite", workflowID: Self.workflowID,
                    sessionID: Self.sessionID, channelPath: "/tmp/q"
                )
        )
    }

    // MARK: - Helpers

    private static func makeDatabase() throws -> any DatabaseWriter {
        let database = try openWorkflowDatabase(at: temporaryDirectory())
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        return database
    }

    /// Opens the Session and starts a running Turn on it that switches `ask_user` on or leaves it off,
    /// as the Agent does.
    @discardableResult
    private static func startTurn(
        _ database: any DatabaseWriter, sessionID: UUID = sessionID, switchedOn tool: TurnTool? = nil,
        askUserSwitchedOn: Bool
    ) throws -> UUID {
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/repo", mode: "readOnly",
                    kind: SessionKind.design.rawValue, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        let turnID = UUID()
        try recordTurnStart(
            in: database, turnID: turnID, sessionID: sessionID, userPrompt: "Go",
            switchedOn: tool, askUserSwitchedOn: askUserSwitchedOn, at: fixedDate
        )
        return turnID
    }

    private static func temporaryDirectory() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("AskUserTests-\(UUID().uuidString)", isDirectory: true)
    }

    /// One well-formed `tools/call` for a single question, carrying the tool_use id in `_meta` the way
    /// the Harness sends it.
    private static func parameters(callID: String, header: String, question: String) -> CallTool.Parameters {
        CallTool.Parameters(
            name: "ask_user",
            arguments: questionsArgument(header: header, question: question),
            meta: Metadata(additionalFields: ["claudecode/toolUseId": .string(callID)])
        )
    }

    /// The raw `questions` argument for one two-option question, as the model would send it.
    private static func questionsArgument(header: String, question: String) -> [String: Value] {
        [
            "questions": .array([
                .object([
                    "header": .string(header),
                    "question": .string(question),
                    "multiSelect": .bool(false),
                    "options": .array([
                        .object(["label": .string("Yes"), "description": .string("Go ahead")]),
                        .object(["label": .string("No"), "description": .string("Don't")]),
                    ]),
                ])
            ])
        ]
    }

    private static func text(of result: CallTool.Result) throws -> String {
        guard case .text(let text, _, _) = try #require(result.content.first) else {
            throw AskUserTestFailure.notText
        }
        return text
    }

    /// Polls until `condition` holds. The channel is file-driven, so a test asserting on the effect of a
    /// write it didn't make has to wait for it.
    private static func eventually(
        _ condition: () throws -> Bool,
        sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while ContinuousClock.now < deadline {
            if try condition() { return }
            try await Task.sleep(for: .milliseconds(5))
        }
        Issue.record("Condition never held", sourceLocation: sourceLocation)
    }
}

private enum AskUserTestFailure: Error {
    case notText
}

/// What the caller's handler was asked, recorded from the task serving the channel.
private actor QuestionRecorder {
    private(set) var received: [[Question]] = []

    func record(_ questions: [Question]) {
        received.append(questions)
    }
}
