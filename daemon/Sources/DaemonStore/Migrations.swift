import SQLiteData

extension DatabaseMigrator {
  /// Every migration of the daemon's database, oldest first. Never rename or remove one that has shipped.
  static var daemon: Self {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("Create 'events' table", migrate: createTableEvents(_:))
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
