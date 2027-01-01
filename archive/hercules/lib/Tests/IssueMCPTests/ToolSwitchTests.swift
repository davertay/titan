import Dependencies
import Foundation
import MCP
import SQLiteData
import Store
import Testing

@testable import IssueMCP

/// The per-Turn switch (ADR 0012): the tools server is attached to every Session, and `create_issue`
/// and `write_artifact` work only in a Turn whose row switches them on.
@Suite("ToolSwitch")
struct ToolSwitchTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private static let workflowID = UUID(1)
    private static let sessionID = UUID(2)

    // MARK: - create_issue

    @Test func createIssueIsRefusedWhenSwitchedOff() throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, switchedOn: nil)

        let result = Self.call(HerculesMCP.createIssueToolName, Self.createArguments, database: database)

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == toolNotAvailableText("create_issue"))
        #expect(try database.read { db in try IssueRow.fetchCount(db) } == 0)
    }

    @Test func createIssueCreatesTheIssueWhenSwitchedOn() throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, switchedOn: .createIssue)

        let result = withDependencies {
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
        } operation: {
            Self.call(HerculesMCP.createIssueToolName, Self.createArguments, database: database)
        }

        #expect(result.isError != true)
        #expect(try Self.text(of: result) == "Created Issue #1.")
        let row = try #require(try database.read { db in try IssueRow.fetchOne(db) })
        #expect(row.title == "Add issue table")
        #expect(row.workflowID == Self.workflowID)
    }

    /// The switch goes off with the Turn it was on for.
    @Test func createIssueIsRefusedOnceItsTurnHasFinished() throws {
        let database = try Self.makeDatabase()
        let turnID = try Self.startTurn(database, switchedOn: .createIssue)
        let durationMs: Int? = 1_000
        try database.write { db in
            try TurnRow.find(turnID).update { $0.durationMs = durationMs }.execute(db)
        }

        let result = Self.call(HerculesMCP.createIssueToolName, Self.createArguments, database: database)

        #expect(result.isError == true)
        #expect(try database.read { db in try IssueRow.fetchCount(db) } == 0)
    }

    /// A switch is one Session's: another Session's Turn switching a tool on leaves this one's off.
    @Test func createIssueIsRefusedWhenAnotherSessionSwitchedItOn() throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, sessionID: UUID(3), switchedOn: .createIssue)

        let result = Self.call(HerculesMCP.createIssueToolName, Self.createArguments, database: database)

        #expect(result.isError == true)
        #expect(try database.read { db in try IssueRow.fetchCount(db) } == 0)
    }

    // MARK: - write_artifact

    @Test func writeArtifactIsRefusedWhenSwitchedOff() throws {
        let database = try Self.makeDatabase()
        // The commit Turn's switch doesn't cover the writer.
        try Self.startTurn(database, switchedOn: .createIssue)

        let result = Self.call(
            HerculesMCP.writeArtifactToolName, ["markdown": .string("# Doc")], database: database
        )

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == toolNotAvailableText("write_artifact"))
    }

    @Test func writeArtifactWritesToThePathTheSwitchCarries() throws {
        let database = try Self.makeDatabase()
        let url = FileManager.default.temporaryDirectory
            .appendingPathComponent("ToolSwitchTests-\(UUID().uuidString)/phases/design/summary.md")
        try Self.startTurn(database, switchedOn: .writeArtifact(url))

        let result = Self.call(
            HerculesMCP.writeArtifactToolName,
            ["markdown": .string("# Design"), "path": .string("/tmp/elsewhere.md")],
            database: database
        )

        #expect(result.isError != true)
        #expect(try String(contentsOf: url, encoding: .utf8) == "# Design")
    }

    // MARK: - propose_issue

    /// Validate's proposer isn't switched: it is served for the Session's whole life.
    @Test func proposeIssueIsServedWithoutASwitch() throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, switchedOn: nil)

        let result = withDependencies {
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
        } operation: {
            Self.call(
                HerculesMCP.proposeIssueToolName,
                ["title": .string("Fix it"), "body": .string("The spec.")],
                database: database,
                validate: true
            )
        }

        #expect(try Self.text(of: result) == HerculesMCP.proposedIssueText(number: 1))
        let row = try #require(try database.read { db in try IssueRow.fetchOne(db) })
        #expect(row.status == "proposed")
    }

    @Test func proposeIssueIsUnknownOutsideValidate() throws {
        let database = try Self.makeDatabase()
        try Self.startTurn(database, switchedOn: nil)

        let result = Self.call(
            HerculesMCP.proposeIssueToolName,
            ["title": .string("Fix it"), "body": .string("The spec.")],
            database: database
        )

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == "Unknown tool propose_issue.")
    }

    // MARK: - Helpers

    private static let createArguments: [String: Value] = [
        "number": .int(1), "title": .string("Add issue table"), "body": .string("The bulk spec."),
    ]

    private static func call(
        _ name: String, _ arguments: [String: Value], database: any DatabaseWriter, validate: Bool = false
    ) -> CallTool.Result {
        issueServerCall(
            CallTool.Parameters(name: name, arguments: arguments),
            workflowID: workflowID, sessionID: sessionID, database: database, validate: validate
        )
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("ToolSwitchTests-\(UUID().uuidString)", isDirectory: true)
        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        return database
    }

    /// Opens the Session if need be and starts a running Turn on it, as the Agent does.
    @discardableResult
    private static func startTurn(
        _ database: any DatabaseWriter, sessionID: UUID = sessionID, switchedOn tool: TurnTool?
    ) throws -> UUID {
        try database.write { db in
            try SessionRow.insert {
                SessionRow(
                    id: sessionID, workflowID: workflowID, worktreePath: "/repo", mode: "readOnly",
                    kind: SessionKind.allocate.rawValue, createdAt: fixedDate, updatedAt: fixedDate
                )
            }
            .execute(db)
        }
        let turnID = UUID()
        try recordTurnStart(
            in: database, turnID: turnID, sessionID: sessionID, userPrompt: "Go",
            switchedOn: tool, at: fixedDate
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
