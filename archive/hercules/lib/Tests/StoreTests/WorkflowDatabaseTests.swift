import Dependencies
import Foundation
import SQLiteData
import Testing

@testable import Store

@Suite("WorkflowDatabase")
struct WorkflowDatabaseTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test func openCreatesAllTablesEmpty() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let database = try openWorkflowDatabase(at: dir)

        let counts = try database.read { db in
            (
                workflows: try WorkflowRow.fetchAll(db).count,
                phases: try PhaseRow.fetchAll(db).count,
                sessions: try SessionRow.fetchAll(db).count,
                turns: try TurnRow.fetchAll(db).count,
                messageRuns: try MessageRunRow.fetchAll(db).count,
                toolCalls: try ToolCallRow.fetchAll(db).count,
                plans: try PlanRow.fetchAll(db).count,
                updates: try SessionUpdateRow.fetchAll(db).count
            )
        }

        #expect(counts.workflows == 0)
        #expect(counts.phases == 0)
        #expect(counts.sessions == 0)
        #expect(counts.turns == 0)
        #expect(counts.messageRuns == 0)
        #expect(counts.toolCalls == 0)
        #expect(counts.plans == 0)
        #expect(counts.updates == 0)
    }

    @Test func reopeningAndReapplyingSchemaIsIdempotent() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        // Opening the same directory twice must not error.
        _ = try openWorkflowDatabase(at: dir)
        let database = try openWorkflowDatabase(at: dir)

        // Re-running migrations against an already-migrated connection must be a no-op, not an error.
        var migrator = DatabaseMigrator()
        registerWorkflowMigrations(&migrator)
        try migrator.migrate(database)

        // Schema is intact and a row can still be inserted and read back.
        let id = UUID(0)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: id, repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
        }
        let rows = try database.read { db in try WorkflowRow.fetchAll(db) }
        #expect(rows.count == 1)
        #expect(rows.first?.id == id)
        #expect(rows.first?.repoPath == "/repo")
    }

    @Test func sessionRowPersistsKind() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }

        let database = try openWorkflowDatabase(at: dir)
        let workflowID = UUID(0)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(1), workflowID: workflowID, worktreePath: "/repo", mode: "readOnly",
                    kind: "prd", createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
            }
            .execute(db)
        }

        let row = try database.read { db in try SessionRow.fetchOne(db) }
        #expect(row?.kind == "prd")
    }

    @Test func thePullRequestIsStoredOnTheWorkflowRow() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let workflowID = UUID(0)
        let later = Self.fixedDate.addingTimeInterval(60)

        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
        }
        #expect(try database.read { db in try WorkflowRow.fetchOne(db) }?.pullRequest == nil)

        try database.setPullRequest(
            workflowID: workflowID, number: 42, url: URL(string: "https://github.com/acme/widgets/pull/42")!, now: later
        )

        let row = try #require(try database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pullRequestNumber == 42)
        #expect(row.pullRequest == URL(string: "https://github.com/acme/widgets/pull/42"))
        #expect(row.updatedAt == later)
    }

    @Test func thePushedCommitIsStoredOnTheWorkflowRow() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let workflowID = UUID(0)
        let later = Self.fixedDate.addingTimeInterval(60)

        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
        }
        #expect(try database.read { db in try WorkflowRow.fetchOne(db) }?.pushedCommit == nil)

        try database.setPushedCommit(workflowID: workflowID, sha: "abc123", now: later)

        let row = try #require(try database.read { db in try WorkflowRow.fetchOne(db) })
        #expect(row.pushedCommit == "abc123")
        #expect(row.updatedAt == later)
    }

    @Test func theSlugIsStoredOnTheWorkflowRowAndDefaultsToEmpty() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let workflowID = UUID(0)

        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: workflowID, repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
        }
        #expect(try database.read { db in try WorkflowRow.fetchOne(db) }?.slug == "")

        try database.write { db in
            try WorkflowRow
                .where { $0.id.eq(workflowID) }
                .update { $0.slug = "human-readable-pr-branches" }
                .execute(db)
        }

        #expect(try database.read { db in try WorkflowRow.fetchOne(db) }?.slug == "human-readable-pr-branches")
    }

    @Test func toolCallsRecordedBeforeThePermissionColumnOpenWithNoVerdict() throws {
        let database = try DatabaseQueue()
        var migrator = DatabaseMigrator()
        registerWorkflowMigrations(&migrator)
        try migrator.migrate(database, upTo: "Add branch prefix to workflow")

        let turnID = UUID(2)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: UUID(0), repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(1), workflowID: UUID(0), worktreePath: "/repo", mode: "readOnly", kind: "design",
                    createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
            }
            .execute(db)
            // Not through `TurnRow`, which has columns added since.
            try #sql(
                """
                INSERT INTO "turn" ("id", "sessionID", "createdAt", "updatedAt")
                VALUES (\(turnID), \(UUID(1)), \(Self.fixedDate), \(Self.fixedDate))
                """
            )
            .execute(db)
            // The row as written before the column existed, so not through `ToolCallRow`.
            try #sql(
                """
                INSERT INTO "tool_call" ("id", "turnID", "position", "toolCallID", "createdAt", "updatedAt")
                VALUES (\(UUID(3)), \(turnID), 0, 'call-1', \(Self.fixedDate), \(Self.fixedDate))
                """
            )
            .execute(db)
        }

        try migrator.migrate(database)

        let row = try #require(try database.read { db in try ToolCallRow.fetchOne(db) })
        #expect(row.toolCallID == "call-1")
        #expect(row.permission == nil)
        #expect(row.permissionValue == nil)
    }

    @Test func theToolCallPermissionRoundTripsThroughItsColumn() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try openWorkflowDatabase(at: dir)
        let turnID = UUID(2)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: UUID(0), repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(1), workflowID: UUID(0), worktreePath: "/repo", mode: "readOnly", kind: "design",
                    createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
            }
            .execute(db)
            try TurnRow.insert {
                TurnRow(id: turnID, sessionID: UUID(1), createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
            try ToolCallRow.insert {
                ToolCallRow(
                    id: UUID(3), turnID: turnID, position: 0, toolCallID: "call-1",
                    permission: ToolCallPermission.refused.rawValue, createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
                ToolCallRow(
                    id: UUID(4), turnID: turnID, position: 1, toolCallID: "call-2",
                    permission: ToolCallPermission.allowed.rawValue, createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
                ToolCallRow(
                    id: UUID(5), turnID: turnID, position: 2, toolCallID: "call-3",
                    createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
            }
            .execute(db)
        }

        let rows = try database.read { db in try ToolCallRow.order { $0.position }.fetchAll(db) }
        #expect(rows.map(\.permissionValue) == [.refused, .allowed, nil])
    }

    @Test func turnsRecordedBeforeTheOriginColumnOpenAsUserTurns() throws {
        let database = try DatabaseQueue()
        var migrator = DatabaseMigrator()
        registerWorkflowMigrations(&migrator)
        try migrator.migrate(database, upTo: "Add the permission verdict to tool_call")

        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: UUID(0), repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(1), workflowID: UUID(0), worktreePath: "/repo", mode: "readOnly", kind: "design",
                    createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
            }
            .execute(db)
            // The row as written before the columns existed, so not through `TurnRow`.
            try #sql(
                """
                INSERT INTO "turn" ("id", "sessionID", "userPrompt", "createdAt", "updatedAt")
                VALUES (\(UUID(2)), \(UUID(1)), 'hello', \(Self.fixedDate), \(Self.fixedDate))
                """
            )
            .execute(db)
        }

        try migrator.migrate(database)

        let row = try #require(try database.read { db in try TurnRow.fetchOne(db) })
        #expect(row.userPrompt == "hello")
        #expect(row.origin == "user")
        #expect(row.hostLabel == nil)
        #expect(row.originValue == .user)
    }

    @Test func theTurnOriginRoundTripsThroughItsColumns() throws {
        let dir = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: dir) }
        let database = try openWorkflowDatabase(at: dir)
        try database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: UUID(0), repoPath: "/repo", createdAt: Self.fixedDate, updatedAt: Self.fixedDate)
            }
            .execute(db)
            try SessionRow.insert {
                SessionRow(
                    id: UUID(1), workflowID: UUID(0), worktreePath: "/repo", mode: "readOnly", kind: "design",
                    createdAt: Self.fixedDate, updatedAt: Self.fixedDate
                )
            }
            .execute(db)
        }
        try recordTurnStart(
            in: database, turnID: UUID(2), sessionID: UUID(1), userPrompt: "typed", at: Self.fixedDate
        )
        try recordTurnStart(
            in: database, turnID: UUID(3), sessionID: UUID(1), userPrompt: "injected",
            origin: .host(label: "Generate PRD"), at: Self.fixedDate.addingTimeInterval(1)
        )

        let rows = try database.read { db in try TurnRow.order { $0.createdAt }.fetchAll(db) }
        #expect(rows.map(\.origin) == ["user", "host"])
        #expect(rows.map(\.hostLabel) == [nil, "Generate PRD"])
        #expect(rows.map(\.originValue) == [.user, .host(label: "Generate PRD")])
    }

    private static func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("StoreTests-\(UUID().uuidString)", isDirectory: true)
    }
}
