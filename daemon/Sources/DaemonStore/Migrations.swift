import SQLiteData

extension DatabaseMigrator {
  /// Every migration of the daemon's database, oldest first. Never rename or remove one that has shipped.
  static var daemon: Self {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("Create 'events' table", migrate: createTableEvents(_:))
    migrator.registerMigration("Create 'commandResults' table", migrate: createTableCommandResults(_:))
    migrator.registerMigration("Create 'hostEvents' table", migrate: createTableHostEvents(_:))
    migrator.registerMigration("Create 'hostCommands' table", migrate: createTableHostCommands(_:))
    migrator.registerMigration("Create 'hostSessions' table", migrate: createTableHostSessions(_:))
    return migrator
  }
}

// `AUTOINCREMENT` keeps the numbers of deleted events from being reused.
private func createTableEvents(_ db: Database) throws {
  try #sql(
    """
    CREATE TABLE "events" (
      "sequence" INTEGER PRIMARY KEY AUTOINCREMENT,
      "name" TEXT NOT NULL,
      "payload" TEXT NOT NULL,
      "createdAt" TEXT NOT NULL
    ) STRICT
    """
  )
  .execute(db)
}

private func createTableCommandResults(_ db: Database) throws {
  try #sql(
    """
    CREATE TABLE "commandResults" (
      "commandID" TEXT NOT NULL PRIMARY KEY,
      "command" TEXT NOT NULL,
      "contentHash" TEXT NOT NULL,
      "outcome" TEXT NOT NULL,
      "createdAt" TEXT NOT NULL
    ) STRICT
    """
  )
  .execute(db)
}

private func createTableHostEvents(_ db: Database) throws {
  try #sql(
    """
    CREATE TABLE "hostEvents" (
      "sessionID" TEXT NOT NULL,
      "seq" INTEGER NOT NULL,
      "commandID" TEXT NOT NULL,
      "content" TEXT NOT NULL,
      PRIMARY KEY ("sessionID", "seq")
    ) STRICT
    """
  )
  .execute(db)
}

private func createTableHostCommands(_ db: Database) throws {
  try #sql(
    """
    CREATE TABLE "hostCommands" (
      "position" INTEGER PRIMARY KEY AUTOINCREMENT,
      "sessionID" TEXT NOT NULL,
      "commandID" TEXT NOT NULL,
      "content" TEXT NOT NULL,
      UNIQUE ("sessionID", "commandID")
    ) STRICT
    """
  )
  .execute(db)
}

private func createTableHostSessions(_ db: Database) throws {
  try #sql(
    """
    CREATE TABLE "hostSessions" (
      "sessionID" TEXT NOT NULL PRIMARY KEY,
      "tokenHash" TEXT NOT NULL UNIQUE
    ) STRICT
    """
  )
  .execute(db)
}
