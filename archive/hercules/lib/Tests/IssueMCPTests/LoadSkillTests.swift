import Dependencies
import Foundation
import MCP
import SQLiteData
import Store
import Testing

@testable import IssueMCP

/// `load_skill` (ADR 0013): served to every Session, it hands back the Skill the running Turn records —
/// its text and its folder's absolute path — so the agent can re-read it after compaction.
@Suite("LoadSkill")
struct LoadSkillTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private static let workflowID = UUID(1)
    private static let sessionID = UUID(2)

    @Test func returnsTheActiveSkillsTextAndItsFoldersAbsolutePath() throws {
        let database = try Self.makeDatabase()
        let skill = try Self.makeSkill(named: "grill-me", text: "# Grill me\n\nAsk one question at a time.")
        try Self.startTurn(database, skill: skill)

        let result = Self.call(database: database)

        #expect(result.isError != true)
        let text = try Self.text(of: result)
        #expect(text.contains("Skill: grill-me"))
        #expect(text.contains("Folder: \(skill.deletingLastPathComponent().path)"))
        #expect(skill.deletingLastPathComponent().path.hasPrefix("/"))
        #expect(text.hasSuffix("# Grill me\n\nAsk one question at a time."))
    }

    /// The Skill is read from the running Turn, so a Session whose Skill changed hands back the new one.
    @Test func returnsTheSkillOfTheRunningTurn() throws {
        let database = try Self.makeDatabase()
        let grill = try Self.makeSkill(named: "grill-me", text: "Grill.")
        let carve = try Self.makeSkill(named: "to-issues", text: "Carve.")
        let first = try Self.startTurn(database, skill: grill)
        let durationMs: Int? = 1_000
        try database.write { db in
            try TurnRow.find(first).update { $0.durationMs = durationMs }.execute(db)
        }
        try Self.startTurn(database, skill: carve, at: Self.fixedDate.addingTimeInterval(60))

        let text = try Self.text(of: Self.call(database: database))

        #expect(text.contains("Skill: to-issues"))
        #expect(text.hasSuffix("Carve."))
    }

    @Test func saysSoWhenNoSkillIsActive() throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, skill: nil)

        let result = Self.call(database: database)

        #expect(result.isError != true)
        #expect(try Self.text(of: result) == "No Skill is active this Turn.")
    }

    @Test(arguments: [false, true])
    func isListedOnEveryHerculesToolsServer(validate: Bool) async throws {
        let (clientTransport, serverTransport) = await InMemoryTransport.createConnectedPair()
        let server = await makeHerculesMCPServer(
            workflowID: Self.workflowID, sessionID: Self.sessionID, database: try Self.makeDatabase(),
            channelDirectory: FileManager.default.temporaryDirectory
                .appendingPathComponent("LoadSkillTests-\(UUID().uuidString)", isDirectory: true),
            validate: validate
        )
        try await server.start(transport: serverTransport)
        let client = Client(name: "LoadSkillTests", version: "1.0.0")
        try await client.connect(transport: clientTransport)
        defer {
            Task {
                await client.disconnect()
                await server.stop()
            }
        }

        #expect(try await client.listTools().tools.map(\.name).contains(HerculesMCP.loadSkillToolName))
    }

    // MARK: - Helpers

    private static func call(database: any DatabaseWriter) -> CallTool.Result {
        issueServerCall(
            CallTool.Parameters(name: HerculesMCP.loadSkillToolName, arguments: [:]),
            workflowID: workflowID, sessionID: sessionID, database: database, validate: false
        )
    }

    /// A Skill folder holding a `SKILL.md`, as the app bundle ships them.
    private static func makeSkill(named name: String, text: String) throws -> URL {
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("LoadSkillTests-\(UUID().uuidString)/\(name)", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let file = folder.appendingPathComponent("SKILL.md")
        try text.write(to: file, atomically: true, encoding: .utf8)
        return file
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("LoadSkillTests-\(UUID().uuidString)", isDirectory: true)
        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/repo", mode: "readOnly",
                    kind: SessionKind.design.rawValue, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        return database
    }

    /// Starts a running Turn with `skill` active, as the Agent does.
    @discardableResult
    private static func startTurn(
        _ database: any DatabaseWriter, skill: URL?, at date: Date = fixedDate
    ) throws -> UUID {
        let turnID = UUID()
        try recordTurnStart(
            in: database, turnID: turnID, sessionID: sessionID, userPrompt: "Go", skill: skill, at: date
        )
        return turnID
    }

    private static func text(of result: CallTool.Result) throws -> String {
        guard case .text(let text, _, _) = try #require(result.content.first) else {
            Issue.record("Expected a text result")
            return ""
        }
        return text
    }
}
