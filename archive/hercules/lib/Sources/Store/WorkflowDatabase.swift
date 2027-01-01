import Foundation
import SQLiteData

/// The Workflow's SQLite file within its directory — the one derivation shared by the opener, the
/// launcher's listing scan, and the issue server's `--db` launch argument.
public func workflowDatabaseURL(in directory: URL) -> URL {
    directory.appendingPathComponent("workflow.sqlite")
}

/// The hidden PRD the Allocate bridge writes within the Workflow's directory. Not a Phase Artifact, so
/// it's located by path, not by a completed Phase row; Workflows that took the small path have none.
public func workflowPRDURL(in directory: URL) -> URL {
    directory
        .appending(path: "phases/prd", directoryHint: .isDirectory)
        .appending(path: "prd.md")
}

/// Creates or opens a Workflow's SQLite database, applying migrations idempotently — safe on every
/// launch.
public func openWorkflowDatabase(at directory: URL) throws -> any DatabaseWriter {
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    let path = workflowDatabaseURL(in: directory).path
    // The create-issue MCP server writes Issues from a separate process (ADR 0006) while the app streams
    // the live transcript into the same WAL database. SQLite allows only one writer at a time, so without
    // a busy timeout a contending `BEGIN IMMEDIATE` fails outright with "database is locked". Wait and
    // retry for a few seconds instead.
    var configuration = Configuration()
    configuration.busyMode = .timeout(5)
    let database = try defaultDatabase(path: path, configuration: configuration)
    var migrator = DatabaseMigrator()
    registerWorkflowMigrations(&migrator)
    try migrator.migrate(database)
    return database
}

func registerWorkflowMigrations(_ migrator: inout DatabaseMigrator) {
    migrator.registerMigration("Create per-Workflow schema") { db in
        try #sql(
            """
            CREATE TABLE "workflow" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "repoPath" TEXT NOT NULL DEFAULT '',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "phase" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "workflowID" TEXT NOT NULL REFERENCES "workflow"("id") ON DELETE CASCADE,
              "kind" TEXT NOT NULL,
              "status" TEXT NOT NULL,
              "artifactPath" TEXT,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "session" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "workflowID" TEXT NOT NULL REFERENCES "workflow"("id") ON DELETE CASCADE,
              "worktreePath" TEXT NOT NULL,
              "mode" TEXT NOT NULL,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "turn" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "sessionID" TEXT NOT NULL REFERENCES "session"("id") ON DELETE CASCADE,
              "userPrompt" TEXT NOT NULL DEFAULT '',
              "finalAnswer" TEXT,
              "isError" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0,
              "durationMs" INTEGER,
              "costUSD" REAL,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "content_block" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "turnID" TEXT NOT NULL REFERENCES "turn"("id") ON DELETE CASCADE,
              "position" INTEGER NOT NULL,
              "role" TEXT NOT NULL,
              "kind" TEXT NOT NULL,
              "text" TEXT NOT NULL DEFAULT '',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(#"CREATE INDEX "index_phase_on_workflowID" ON "phase"("workflowID")"#)
            .execute(db)
        try #sql(#"CREATE INDEX "index_session_on_workflowID" ON "session"("workflowID")"#)
            .execute(db)
        try #sql(#"CREATE INDEX "index_turn_on_sessionID" ON "turn"("sessionID")"#)
            .execute(db)
        try #sql(#"CREATE INDEX "index_content_block_on_turnID" ON "content_block"("turnID")"#)
            .execute(db)
    }

    migrator.registerMigration("Add toolName to content_block") { db in
        try #sql(
            """
            ALTER TABLE "content_block" ADD COLUMN "toolName" TEXT
            """
        )
        .execute(db)
    }

    // ADR 0005. Pre-existing rows predate the split and could only have been Design, so default there.
    migrator.registerMigration("Add kind to session") { db in
        try #sql(
            """
            ALTER TABLE "session" ADD COLUMN "kind" TEXT NOT NULL DEFAULT 'design'
            """
        )
        .execute(db)
    }

    // Tags an Execute write Session with the Issue's `number` so its transcript is recoverable; null
    // for chat-surface Sessions.
    migrator.registerMigration("Add issueNumber to session") { db in
        try #sql(
            """
            ALTER TABLE "session" ADD COLUMN "issueNumber" INTEGER
            """
        )
        .execute(db)
    }

    // `dependencies` holds a JSON array of referenced per-Workflow `number`s — a field, not a join table.
    migrator.registerMigration("Create issue table") { db in
        try #sql(
            """
            CREATE TABLE "issue" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "workflowID" TEXT NOT NULL REFERENCES "workflow"("id") ON DELETE CASCADE,
              "number" INTEGER NOT NULL,
              "title" TEXT NOT NULL DEFAULT '',
              "body" TEXT NOT NULL DEFAULT '',
              "dependencies" TEXT NOT NULL DEFAULT '[]',
              "status" TEXT NOT NULL DEFAULT 'new',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(#"CREATE INDEX "index_issue_on_workflowID" ON "issue"("workflowID")"#)
            .execute(db)
    }

    // Captures why an Execute run of the Issue failed; null unless `status` is `failed`.
    migrator.registerMigration("Add failureReason to issue") { db in
        try #sql(
            """
            ALTER TABLE "issue" ADD COLUMN "failureReason" TEXT
            """
        )
        .execute(db)
    }

    // One row per (workflowID, kind), upserted per Validate run — no run history. Idle (never run) is the
    // absence of a row. `sessionID` forward-links the run's Session (a loose link, like `session.issueNumber`
    // — no FK). A partial unique index over the non-deleted rows enforces the one-row-per-Persona invariant
    // and doubles as the `workflowID` lookup index.
    migrator.registerMigration("Create review table") { db in
        try #sql(
            """
            CREATE TABLE "review" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "workflowID" TEXT NOT NULL REFERENCES "workflow"("id") ON DELETE CASCADE,
              "kind" TEXT NOT NULL,
              "status" TEXT NOT NULL,
              "summary" TEXT,
              "failureReason" TEXT,
              "sessionID" TEXT,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            #"""
            CREATE UNIQUE INDEX "index_review_on_workflowID_kind"
              ON "review"("workflowID", "kind") WHERE "isDeleted" = 0
            """#
        )
        .execute(db)
    }

    // The user-editable Workflow title, shown after the repo name in the window title bar and launcher.
    // Empty means unnamed — the UI falls back to the bare repo name.
    migrator.registerMigration("Add title to workflow") { db in
        try #sql(
            """
            ALTER TABLE "workflow" ADD COLUMN "title" TEXT NOT NULL DEFAULT ''
            """
        )
        .execute(db)
    }

    // Historical: a per-Workflow `mode` column from the two-topology era (standard/small). The topology
    // is now a single linear stream, so nothing reads this column; the migration stays to keep the
    // on-disk schema of already-migrated Workflows valid, and new rows fall back to its `'standard'`
    // default.
    migrator.registerMigration("Add mode to workflow") { db in
        try #sql(
            """
            ALTER TABLE "workflow" ADD COLUMN "mode" TEXT NOT NULL DEFAULT 'standard'
            """
        )
        .execute(db)
    }

    // Historical: the per-Workflow opt-in to loading the repository's own `.claude/` settings into the
    // Claude CLI. Dropped again below now that Hercules no longer overrides an agent's configuration.
    migrator.registerMigration("Add trustsRepositorySettings to workflow") { db in
        try #sql(
            """
            ALTER TABLE "workflow" ADD COLUMN "trustsRepositorySettings" INTEGER NOT NULL DEFAULT 0
            """
        )
        .execute(db)
    }

    // The HEAD an Issue's work must move off, captured at its first Execute attempt and kept across
    // re-runs. Without it the run could only ask "did HEAD advance during *this* attempt?", which reads an
    // attempt that correctly finds its predecessor's work already committed as a failure.
    migrator.registerMigration("Add baselineSHA to issue") { db in
        try #sql(
            """
            ALTER TABLE "issue" ADD COLUMN "baselineSHA" TEXT
            """
        )
        .execute(db)
    }

    // A Session's identity on the agent's side, and the Agent profile it started with (ACP). Rows from
    // before are left null: those Sessions can't be reopened, and aren't migrated.
    migrator.registerMigration("Add agentSessionID and agentProfileID to session") { db in
        try #sql(
            """
            ALTER TABLE "session" ADD COLUMN "agentSessionID" TEXT
            """
        )
        .execute(db)
        try #sql(
            """
            ALTER TABLE "session" ADD COLUMN "agentProfileID" TEXT
            """
        )
        .execute(db)
    }

    // The trust-repository-settings opt-in went with the Claude CLI: an ACP agent loads whatever
    // settings its own configuration says to.
    migrator.registerMigration("Drop trustsRepositorySettings from workflow") { db in
        try #sql(
            """
            ALTER TABLE "workflow" DROP COLUMN "trustsRepositorySettings"
            """
        )
        .execute(db)
    }

    // ADR 0002. The Transcript is projected from ACP `session/update`s rather than Claude content blocks:
    // message runs, tool calls updated in place, the Turn's plan, its usage, and each update's original
    // JSON. Claude-era Transcripts are abandoned, not migrated.
    migrator.registerMigration("Replace content_block with ACP transcript rows") { db in
        try #sql(#"DROP TABLE "content_block""#).execute(db)

        try #sql(
            """
            CREATE TABLE "message_run" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "turnID" TEXT NOT NULL REFERENCES "turn"("id") ON DELETE CASCADE,
              "position" INTEGER NOT NULL,
              "kind" TEXT NOT NULL,
              "text" TEXT NOT NULL DEFAULT '',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "tool_call" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "turnID" TEXT NOT NULL REFERENCES "turn"("id") ON DELETE CASCADE,
              "position" INTEGER NOT NULL,
              "toolCallID" TEXT NOT NULL,
              "title" TEXT NOT NULL DEFAULT '',
              "kind" TEXT,
              "status" TEXT NOT NULL DEFAULT 'pending',
              "content" TEXT NOT NULL DEFAULT '[]',
              "locations" TEXT NOT NULL DEFAULT '[]',
              "rawInput" TEXT,
              "rawOutput" TEXT,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "plan" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "turnID" TEXT NOT NULL REFERENCES "turn"("id") ON DELETE CASCADE,
              "entries" TEXT NOT NULL DEFAULT '[]',
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(
            """
            CREATE TABLE "session_update" (
              "id" TEXT PRIMARY KEY NOT NULL ON CONFLICT REPLACE DEFAULT (uuid()),
              "turnID" TEXT NOT NULL REFERENCES "turn"("id") ON DELETE CASCADE,
              "sequence" INTEGER NOT NULL,
              "targetID" TEXT NOT NULL,
              "json" TEXT NOT NULL,
              "createdAt" TEXT NOT NULL,
              "updatedAt" TEXT NOT NULL,
              "isDeleted" INTEGER NOT NULL ON CONFLICT REPLACE DEFAULT 0
            ) STRICT
            """
        )
        .execute(db)

        try #sql(#"CREATE INDEX "index_message_run_on_turnID" ON "message_run"("turnID")"#)
            .execute(db)
        try #sql(#"CREATE INDEX "index_tool_call_on_turnID" ON "tool_call"("turnID")"#)
            .execute(db)
        try #sql(#"CREATE UNIQUE INDEX "index_plan_on_turnID" ON "plan"("turnID")"#)
            .execute(db)
        try #sql(#"CREATE INDEX "index_session_update_on_turnID" ON "session_update"("turnID")"#)
            .execute(db)
        try #sql(#"CREATE INDEX "index_session_update_on_targetID" ON "session_update"("targetID")"#)
            .execute(db)

        // Cost was the Claude CLI's per-Turn figure; ACP reports usage and a cumulative Session cost.
        try #sql(#"ALTER TABLE "turn" DROP COLUMN "costUSD""#).execute(db)
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "contextTokens" INTEGER"#).execute(db)
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "contextWindow" INTEGER"#).execute(db)
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "costAmount" REAL"#).execute(db)
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "costCurrency" TEXT"#).execute(db)
    }

    // ADR 0012. A Session's MCP servers are fixed at `session/new`, so the Hercules tools a single Turn
    // may use are switched on by its own row, which the tools server reads on every call.
    migrator.registerMigration("Add the per-Turn tool switch to turn") { db in
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "switchedOnTool" TEXT"#).execute(db)
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "artifactPath" TEXT"#).execute(db)
    }

    // ADR 0012. `ask_user` is attached to every Session too, and switched on by the Turns a human is
    // watching.
    migrator.registerMigration("Add the ask_user switch to turn") { db in
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "askUserSwitchedOn" INTEGER NOT NULL DEFAULT 0"#).execute(db)
    }

    // ADR 0013. A Skill reaches the agent through the prompt and `load_skill`, so each Turn records the
    // Skill it was given, for `load_skill` to read and the next Turn to compare against.
    migrator.registerMigration("Add the active Skill to turn") { db in
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "skillPath" TEXT"#).execute(db)
    }

    // The pull request Validate opened for the Workflow's branch, shown in the Workflow's header on every
    // Phase. Null until one is opened.
    migrator.registerMigration("Add the pull request to workflow") { db in
        try #sql(#"ALTER TABLE "workflow" ADD COLUMN "pullRequestNumber" INTEGER"#).execute(db)
        try #sql(#"ALTER TABLE "workflow" ADD COLUMN "pullRequestURL" TEXT"#).execute(db)
    }

    // The commit the remote-tracking ref pointed at after Validate last pushed the branch. Null until the
    // first push.
    migrator.registerMigration("Add the pushed commit to workflow") { db in
        try #sql(#"ALTER TABLE "workflow" ADD COLUMN "pushedCommit" TEXT"#).execute(db)
    }

    // The part of the Workflow's branch name after `hercules/`, edited beside the title. Empty means no
    // slug.
    migrator.registerMigration("Add slug to workflow") { db in
        try #sql(#"ALTER TABLE "workflow" ADD COLUMN "slug" TEXT NOT NULL DEFAULT ''"#).execute(db)
    }

    // The prefix of the Workflow's branch names, from the config when it was created. Workflows made
    // before the setting existed were all created under `hercules/`.
    migrator.registerMigration("Add branch prefix to workflow") { db in
        try #sql(#"ALTER TABLE "workflow" ADD COLUMN "branchPrefix" TEXT NOT NULL DEFAULT 'hercules'"#).execute(db)
    }

    // ADR 0011. How Hercules answered the agent's permission request for a tool call, shown on its line
    // in the Chat. Null when the agent never asked, as on every call recorded before this column.
    migrator.registerMigration("Add the permission verdict to tool_call") { db in
        try #sql(#"ALTER TABLE "tool_call" ADD COLUMN "permission" TEXT"#).execute(db)
    }

    // Who authored a Turn's prompt, so the Chat can show a prompt Hercules sent from a button as its short
    // label rather than as typed text. Every Turn recorded before these columns reads as typed.
    migrator.registerMigration("Add the origin to turn") { db in
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "origin" TEXT NOT NULL DEFAULT 'user'"#).execute(db)
        try #sql(#"ALTER TABLE "turn" ADD COLUMN "hostLabel" TEXT"#).execute(db)
    }
}
