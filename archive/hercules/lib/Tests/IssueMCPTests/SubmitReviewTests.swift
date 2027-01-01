import Dependencies
import Foundation
import MCP
import SQLiteData
import Store
import Testing

@testable import IssueMCP

/// `submit_review`: served to a Validate Session for its whole life, it writes the Persona's Summary onto
/// the Review the Session runs — the only way a Review gets one.
@Suite("SubmitReview")
struct SubmitReviewTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)
    private static let workflowID = UUID(1)
    private static let sessionID = UUID(2)

    @Test func writesTheSummaryIntoThePersonasReview() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: Self.sessionID)

        let result = Self.call(["summary": .string("## Naming\n\nThe code reads cleanly.")], database: database)

        #expect(result.isError != true)
        #expect(try Self.text(of: result) == "Submitted your review Summary.")
        let row = try #require(try Self.review(database, kind: "code-quality"))
        #expect(row.summary == "## Naming\n\nThe code reads cleanly.")
        // The orchestrator settles the status once the Turn ends.
        #expect(row.status == ReviewStatus.running.rawValue)
    }

    /// The Review is the Session's, never another Persona's running beside it.
    @Test func writesOnlyTheReviewItsSessionRuns() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: Self.sessionID)
        try Self.startReview(database, kind: "security", sessionID: UUID(3))

        _ = Self.call(["summary": .string("Clean.")], database: database)

        #expect(try Self.review(database, kind: "code-quality")?.summary == "Clean.")
        #expect(try Self.review(database, kind: "security")?.summary == nil)
    }

    @Test func aLaterCallReplacesAnEarlierOne() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: Self.sessionID)

        _ = Self.call(["summary": .string("Draft.")], database: database)
        _ = Self.call(["summary": .string("Final.")], database: database)

        #expect(try Self.review(database, kind: "code-quality")?.summary == "Final.")
    }

    @Test func refusesABlankSummary() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: Self.sessionID)

        let result = Self.call(["summary": .string("  \n")], database: database)

        #expect(result.isError == true)
        #expect(try Self.text(of: result).contains("the summary is empty"))
        #expect(try Self.review(database, kind: "code-quality")?.summary == nil)
    }

    @Test func refusesWhenTheSessionRunsNoReview() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: UUID(3))

        let result = Self.call(["summary": .string("Clean.")], database: database)

        #expect(result.isError == true)
        #expect(try Self.text(of: result).contains("no Review is running"))
        #expect(try Self.review(database, kind: "code-quality")?.summary == nil)
    }

    @Test func refusesMalformedArguments() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: Self.sessionID)

        let result = Self.call(["findings": .string("Clean.")], database: database)

        #expect(result.isError == true)
        #expect(try Self.review(database, kind: "code-quality")?.summary == nil)
    }

    @Test func isUnknownOutsideValidate() throws {
        let database = try Self.makeDatabase()
        try Self.startReview(database, kind: "code-quality", sessionID: Self.sessionID)

        let result = Self.call(["summary": .string("Clean.")], database: database, validate: false)

        #expect(result.isError == true)
        #expect(try Self.text(of: result) == "Unknown tool submit_review.")
    }

    @Test func isListedOnlyOnAValidateSessionsToolsServer() {
        for kind in [SessionKind.design, .allocate, .execute, .validate] {
            let descriptor = MCPServer.herculesTools(
                command: "/path/to/Hercules", databasePath: "/tmp/wf/workflow.sqlite",
                workflowID: Self.workflowID, sessionID: Self.sessionID, kind: kind,
                channelDirectory: URL(fileURLWithPath: "/tmp/q", isDirectory: true)
            )
            let launch = HerculesMCPLaunch.parse([descriptor.command] + descriptor.args)
            #expect(launch?.validate == (kind == .validate))
        }
    }

    // MARK: - Helpers

    private static func call(
        _ arguments: [String: Value], database: any DatabaseWriter, validate: Bool = true
    ) -> CallTool.Result {
        withDependencies {
            $0.date.now = fixedDate
        } operation: {
            issueServerCall(
                CallTool.Parameters(name: HerculesMCP.submitReviewToolName, arguments: arguments),
                workflowID: workflowID, sessionID: sessionID, database: database, validate: validate
            )
        }
    }

    private static func makeDatabase() throws -> any DatabaseWriter {
        let dir = FileManager.default.temporaryDirectory
            .appendingPathComponent("SubmitReviewTests-\(UUID().uuidString)", isDirectory: true)
        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        return database
    }

    /// Puts the Persona's Review into `running`, linked to `sessionID`, as the Validate orchestrator does.
    private static func startReview(_ database: any DatabaseWriter, kind: String, sessionID: UUID) throws {
        try withDependencies {
            $0.uuid = UUIDGenerator { UUID() }
        } operation: {
            try database.upsertReview(workflowID: workflowID, kind: kind, to: .running, now: fixedDate)
        }
        try database.setReviewSession(workflowID: workflowID, kind: kind, sessionID: sessionID, now: fixedDate)
    }

    private static func review(_ database: any DatabaseWriter, kind: String) throws -> ReviewRow? {
        try database.read { db in
            try ReviewRow
                .where { $0.workflowID.eq(workflowID) && $0.kind.eq(kind) }
                .fetchOne(db)
        }
    }

    private static func text(of result: CallTool.Result) throws -> String {
        guard case .text(let text, _, _) = try #require(result.content.first) else {
            Issue.record("Expected a text result")
            return ""
        }
        return text
    }
}
