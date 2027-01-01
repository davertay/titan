import SQLiteData

extension DatabaseMigrator {
  /// Registers the migrations of every table that events change, oldest first. Never rename or remove one that has shipped.
  ///
  /// New clients replay old events into the latest tables. After a change to a table or event, old events must still
  /// give the right rows. If they can't, delete the daemon's database instead of migrating it.
  ///
  /// Clients wipe their copies after any change here, and delete every row when the daemon's log is replaced. So don't
  /// insert rows here, or use `ON DELETE RESTRICT` or delete triggers.
  ///
  /// The daemon registers its own migrations too, so neither set may depend on the other's tables.
  public mutating func registerSharedMigrations() {
    registerMigration(
      "Create 'repos', 'workflows' and 'workflowLabels' tables",
      migrate: createTablesReposWorkflowsAndWorkflowLabels(_:)
    )
  }
}

private func createTablesReposWorkflowsAndWorkflowLabels(_ db: Database) throws {
  try #sql(
    """
    CREATE TABLE "repos" (
      "id" TEXT PRIMARY KEY NOT NULL,
      "name" TEXT NOT NULL
    ) STRICT
    """
  )
  .execute(db)

  try #sql(
    """
    CREATE TABLE "workflows" (
      "id" TEXT PRIMARY KEY NOT NULL,
      "number" INTEGER NOT NULL UNIQUE,
      "emoji" TEXT NOT NULL,
      "title" TEXT NOT NULL,
      "repoID" TEXT NOT NULL REFERENCES "repos"("id") ON DELETE CASCADE,
      "kind" TEXT,
      "status" TEXT NOT NULL,
      "attentionReason" TEXT,
      "phase" TEXT NOT NULL,
      "nowLine" TEXT NOT NULL,
      "issuesCompleted" INTEGER,
      "issuesTotal" INTEGER,
      "linesAdded" INTEGER,
      "linesRemoved" INTEGER,
      "spend" REAL NOT NULL,
      "turns" INTEGER NOT NULL,
      "host" TEXT NOT NULL,
      "agentSeconds" INTEGER,
      "pullRequestNumber" INTEGER,
      "pullRequestChecks" TEXT,
      "updatedAt" TEXT NOT NULL,
      CONSTRAINT "attentionReason_only_when_needsYou"
        CHECK (("status" = 'needsYou') = ("attentionReason" IS NOT NULL)),
      CONSTRAINT "issueProgress_paired"
        CHECK (("issuesCompleted" IS NULL) = ("issuesTotal" IS NULL)),
      CONSTRAINT "linesChanged_paired"
        CHECK (("linesAdded" IS NULL) = ("linesRemoved" IS NULL)),
      CONSTRAINT "pullRequest_paired"
        CHECK (("pullRequestNumber" IS NULL) = ("pullRequestChecks" IS NULL))
    ) STRICT
    """
  )
  .execute(db)
  try #sql(
    """
    CREATE INDEX "index_workflows_on_repoID" ON "workflows"("repoID")
    """
  )
  .execute(db)

  try #sql(
    """
    CREATE TABLE "workflowLabels" (
      "workflowID" TEXT NOT NULL REFERENCES "workflows"("id") ON DELETE CASCADE,
      "label" TEXT NOT NULL,
      PRIMARY KEY ("workflowID", "label")
    ) STRICT
    """
  )
  .execute(db)
}
