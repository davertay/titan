import Dependencies
import Foundation
import SQLiteData

extension DependencyValues {
  /// Opens and migrates the default database. Call once at launch, before creating any model that queries it.
  public mutating func bootstrapDatabase() throws {
    let database = try SQLiteData.defaultDatabase(path: context == .live ? liveDatabasePath() : nil)
    try migrate(database)
    defaultDatabase = database
  }

  #if DEBUG
    /// Opens an empty in-memory database, whatever the context. Call instead of `bootstrapDatabase()`.
    public mutating func bootstrapThrowawayDatabase() throws {
      let database = try DatabaseQueue()
      try migrate(database)
      defaultDatabase = database
    }
  #endif
}

#if DEBUG
  private let developmentDatabaseName = "Titan-dev.db"
#endif

func databaseFileName(environment: [String: String]) -> String {
  #if DEBUG
    if environment["TITAN_DEVELOPMENT_DATABASE"] == "1" {
      return developmentDatabaseName
    }
  #endif
  return "Titan.db"
}

// SQLiteData's default path is shared by every unsandboxed app that uses the library.
private func liveDatabasePath() throws -> String {
  let directory = URL.applicationSupportDirectory.appending(component: "com.handinclaw.titan")
  try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
  let name = databaseFileName(environment: ProcessInfo.processInfo.environment)
  return directory.appending(component: name).path(percentEncoded: false)
}

func migrate(_ database: any DatabaseWriter) throws {
  var migrator = DatabaseMigrator()
  #if DEBUG
    migrator.eraseDatabaseOnSchemaChange = URL(filePath: database.path).lastPathComponent == developmentDatabaseName
  #endif

  migrator.registerMigration(
    "Create 'repos', 'workflows' and 'workflowLabels' tables",
    migrate: createTablesReposWorkflowsAndWorkflowLabels(_:)
  )

  try migrator.migrate(database)
}

private func createTablesReposWorkflowsAndWorkflowLabels(_ db: Database) throws -> Void {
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
