import SQLiteData

/// What the file of a copy holds when it is opened.
enum CopyContents {
  case nothing
  case currentTables
  /// A copy made by a version with other tables, or one whose creation was interrupted.
  case differentTables
  case notACopy

  /// - Parameter migrator: Creates `SavedPosition`'s table first, because that is what marks a file as a copy.
  init(of db: Database, migrator: DatabaseMigrator) throws {
    if try db.tableExists(SavedPosition.tableName) {
      let isCurrent = try migrator.hasCompletedMigrations(db) && !migrator.hasSchemaChanges(db)
      self = isCurrent ? .currentTables : .differentTables
    } else {
      // The migrator creates its own table before the first migration, so an interruption can leave just that.
      let isEmpty = try Self.objects(in: db).isEmpty && migrator.appliedIdentifiers(db).isEmpty
      self = isEmpty ? .nothing : .notACopy
    }
  }

  /// Empties every table except the one with the position.
  static func deleteRows(in db: Database) throws {
    // Lasts until the transaction ends. Without it, the order of the tables would matter.
    try #sql("PRAGMA defer_foreign_keys = ON").execute(db)
    for object in try objects(in: db) where object.type == "table" && object.name != SavedPosition.tableName {
      try #sql("DELETE FROM \(quote: object.name)").execute(db)
    }
    if try db.tableExists("sqlite_sequence") { try #sql(#"DELETE FROM "sqlite_sequence""#).execute(db) }
  }

  private static func objects(in db: Database) throws -> [(type: String, name: String)] {
    try #sql(#"SELECT "type", "name" FROM "sqlite_master""#, as: (String, String).self).fetchAll(db)
      .filter { _, name in !Database.isSQLiteInternalTable(name) && !Database.isGRDBInternalTable(name) }
  }
}
