import ACP
import Clocks
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Store
import Testing

@testable import Agent

/// The fake agent's record mode against the live client: an exchange captured between Hercules and an
/// agent converts into a script the fake agent replays, and the same client runs against it unchanged.
/// The agent recorded here is the fake agent itself; real adapters are recorded by hand, as
/// `Fixtures/ACP/Recorded/README.md` describes, and their scripts replayed below.
@Suite(
    "Recording — fake agent over stdio",
    .timeLimit(.minutes(1)),
    .dependency(\.uuid, .incrementing),
    .dependency(\.date, .constant(Date(timeIntervalSinceReferenceDate: 1_234_567_890))),
    .dependency(\.continuousClock, TestClock())
)
struct RecordingTests {
    @Test func aRecordedTurnConvertsToAScriptTheClientReplaysUnchanged() async throws {
        let agent = try FakeAgent.profile(FakeAgent.opening() + [
            FakeAgent.expectPrompt("look around", preamble: true),
            FakeAgent.thoughtChunk("Reading."),
            FakeAgent.update([
                "sessionUpdate": "tool_call", "toolCallId": "call-1", "title": "Read README.md", "kind": "read",
                "status": "pending",
            ]),
            [
                "request": [
                    "id": "permission-1",
                    "method": "session/request_permission",
                    "params": [
                        "sessionId": .string(FakeAgent.sessionID),
                        "toolCall": ["toolCallId": "call-1", "kind": "read"],
                        "options": [
                            ["optionId": "allow", "name": "Allow", "kind": "allow_once"],
                            ["optionId": "reject", "name": "Reject", "kind": "reject_once"],
                        ],
                    ],
                ],
            ],
            ["expectResponse": ["id": "permission-1"]],
            FakeAgent.update(["sessionUpdate": "tool_call_update", "toolCallId": "call-1", "status": "completed"]),
            FakeAgent.messageChunk("All "),
            FakeAgent.messageChunk("clear."),
            FakeAgent.endTurn(),
        ])
        let captures = FileManager.default.temporaryDirectory.appending(path: "captures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: captures) }

        let recorded = try await transcript(ofTurns: ["look around"], on: recording(agent, into: captures))

        let files = try captureFiles(in: captures)
        try #require(files.count == 1)
        let records = try String(contentsOf: files[0], encoding: .utf8)
            .split(separator: "\n")
            .map { try JSONValue(parsing: Data($0.utf8)) }
        #expect(records.first?["recording"]?["command"] == .array(([agent.command] + agent.arguments).map(JSONValue.string)))
        #expect(records.compactMap { $0["client"]?["method"] } == ["initialize", "session/new", "session/prompt"])
        #expect(records.contains { $0["client"]?["id"] == "permission-1" })
        #expect(records.filter { $0["agent"]?["method"] == "session/update" }.count == 5)
        #expect(records.contains { $0["agent"]?["result"]?["stopReason"] == "end_turn" })
        #expect(records.suffix(2) == [["clientClosed": [:]], ["agentExited": ["status": 0]]])

        let replayed = try await transcript(ofTurns: ["look around"], on: replaying(convert(files)))

        #expect(recorded.turns == [Turn(finalAnswer: "All clear.", isError: false)])
        #expect(recorded.messageRuns == ["thought: Reading.", "message: All clear."])
        #expect(recorded.toolCalls == ["call-1 Read README.md: completed"])
        #expect(replayed == recorded)
    }

    /// Each start of the agent writes its own capture, and several captures convert to a script with a
    /// launch each, in the order they started.
    @Test func eachStartIsCapturedAndConvertsToALaunch() async throws {
        let agent = try FakeAgent.profile(launches: [
            FakeAgent.opening() + [FakeAgent.expectPrompt("hello", preamble: true), FakeAgent.messageChunk("Hi"), FakeAgent.endTurn()],
            FakeAgent.resuming() + [FakeAgent.expectPrompt("again"), FakeAgent.messageChunk("Again"), FakeAgent.endTurn()],
        ])
        let captures = FileManager.default.temporaryDirectory.appending(path: "captures-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: captures) }

        let recorded = try await transcriptAcrossARestart(on: recording(agent, into: captures))
        let files = try captureFiles(in: captures)
        try #require(files.count == 2)
        let script = try convert(files)
        #expect(try JSONValue(parsing: Data(contentsOf: script))["launches"].map { if case .array(let launches) = $0 { launches.count } else { 0 } } == 2)

        let replayed = try await transcriptAcrossARestart(on: replaying(script))

        #expect(recorded.turns.map(\.finalAnswer) == ["Again", "Hi"])
        #expect(replayed == recorded)
    }

    /// Every script recorded against a real adapter still replays against the client: one Session, a
    /// Turn for each prompt it recorded, none of them failing. A client change that breaks this is a
    /// change the adapter never saw, so the script needs recording again.
    @Test func everyRecordedScriptReplaysAgainstTheClient() async throws {
        let recordings = Bundle.module.urls(forResourcesWithExtension: "json", subdirectory: "Fixtures/ACP/Recorded") ?? []
        #expect(!recordings.isEmpty, "No recorded scripts found in Fixtures/ACP/Recorded")
        for script in recordings {
            let json = try JSONValue(parsing: Data(contentsOf: script))
            guard case .array(let steps)? = json["steps"] else {
                Issue.record("\(script.lastPathComponent): a recorded script is one launch of \"steps\"")
                continue
            }
            let prompts = steps.filter { $0["expectRequest"]?["method"] == "session/prompt" }.indices.map { "prompt \($0 + 1)" }
            let replayed = try await transcript(ofTurns: prompts, on: replaying(script))
            #expect(replayed.turns.count == prompts.count, "\(script.lastPathComponent)")
            #expect(replayed.turns.allSatisfy { !$0.isError }, "\(script.lastPathComponent)")
        }
    }

    // MARK: Helpers

    private struct Turn: Equatable {
        var finalAnswer: String?
        var isError: Bool
    }

    /// What a run projected, without the row IDs and dates that differ between runs.
    private struct Transcript: Equatable {
        var turns: [Turn]
        var messageRuns: [String]
        var toolCalls: [String]
    }

    /// A connected profile that records `agent` through the fake agent's record mode, writing its
    /// captures in `directory`.
    private func recording(_ agent: AgentProfile, into directory: URL) -> AgentProfile {
        var profile = AgentProfile(
            name: "Recorder",
            command: FakeAgent.executable.path,
            arguments: ["--record", directory.path, "--", agent.command] + agent.arguments
        )
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))
        return profile
    }

    /// A connected profile that replays `script`.
    private func replaying(_ script: URL) -> AgentProfile {
        var profile = AgentProfile(name: "Replay", command: FakeAgent.executable.path, arguments: ["--script", script.path])
        profile.recordConnect(of: profile.launch, result: .passed(models: .empty))
        return profile
    }

    /// The captures in `directory`, in the order they started.
    private func captureFiles(in directory: URL) throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.pathExtension == "jsonl" }
            .sorted { $0.lastPathComponent < $1.lastPathComponent }
    }

    /// Converts `captures` with the fake agent's `--convert`, and returns the script's file.
    private func convert(_ captures: [URL]) throws -> URL {
        let script = FileManager.default.temporaryDirectory.appending(path: "recorded-\(UUID().uuidString).json")
        FileManager.default.createFile(atPath: script.path, contents: nil)
        let converter = Process()
        converter.executableURL = FakeAgent.executable
        converter.arguments = ["--convert"] + captures.map(\.path)
        converter.standardOutput = try FileHandle(forWritingTo: script)
        try converter.run()
        converter.waitUntilExit()
        try #require(converter.terminationStatus == 0)
        return script
    }

    /// Runs one Session through `profile`, a Turn per prompt, and reads back what it projected.
    private func transcript(ofTurns prompts: [String], on profile: AgentProfile) async throws -> Transcript {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let client = LiveAgentClient()

        try await withConfig(profile) {
            guard let first = prompts.first else { return }
            let session = try await client.start(StartRequest(
                prompt: first,
                worktree: FileManager.default.temporaryDirectory,
                mode: .write,
                database: database,
                workflowID: workflowID,
                kind: .design,
                // Attended, as a Design Chat's Turns are, so they all run on the one process.
                onQuestion: { _ in .cancelled }
            ))
            for prompt in prompts.dropFirst() {
                _ = try await client.send(SendRequest(
                    prompt: prompt, session: session, database: database, onQuestion: { _ in .cancelled }
                ))
            }
            await client.closeSession(session.id)
        }
        return try await read(database)
    }

    /// Runs a Session's first Turn on one client, then its second from a new client that knows it only
    /// by its row, which starts the agent again to reconnect.
    private func transcriptAcrossARestart(on profile: AgentProfile) async throws -> Transcript {
        let (database, workflowID, root) = try WorkflowFixture.make()
        defer { try? FileManager.default.removeItem(at: root) }
        let sessionID = Session.ID(rawValue: UUID())

        try await withConfig(profile) {
            let first = LiveAgentClient()
            _ = try await first.start(StartRequest(
                prompt: "hello",
                worktree: FileManager.default.temporaryDirectory,
                mode: .write,
                database: database,
                workflowID: workflowID,
                kind: .design,
                sessionID: sessionID.rawValue
            ))
            await first.closeSession(sessionID)

            let restarted = LiveAgentClient()
            let session = Session(id: sessionID, worktree: FileManager.default.temporaryDirectory, mode: .write, kind: .design)
            _ = try await restarted.send(SendRequest(prompt: "again", session: session, database: database))
            await restarted.closeSession(sessionID)
        }
        return try await read(database)
    }

    private func read(_ database: any DatabaseWriter) async throws -> Transcript {
        try await database.read { db in
            Transcript(
                turns: try TurnRow.order(by: \.userPrompt).fetchAll(db).map { Turn(finalAnswer: $0.finalAnswer, isError: $0.isError) },
                messageRuns: try MessageRunRow.order(by: \.position).fetchAll(db).map { "\($0.kind): \($0.text)" },
                toolCalls: try ToolCallRow.order(by: \.position).fetchAll(db).map { "\($0.toolCallID) \($0.title): \($0.status)" }
            )
        }
    }

    private func withConfig(_ profile: AgentProfile, _ body: () async throws -> Void) async rethrows {
        try await withDependencies {
            $0.appConfigClient.load = { AppConfig(agentProfiles: [profile], usesAllPhasesAgentChoice: false, phaseAgentChoices: [.design: .init(profile: profile.id)]) }
        } operation: {
            try await body()
        }
    }
}
