import ClientProtocol
import SQLiteData

/// The one row that says which log the copy follows and the last event it has. A new copy has none until its first event.
@Table("syncPosition")
struct SavedPosition: Hashable, Sendable {
  static let migrationName = "Create 'syncPosition' table"

  @Column(primaryKey: true)
  let id: Int
  var logID: String
  var sequence: Int

  var position: LogPosition { LogPosition(logID: logID, sequence: sequence) }

  static func fetchOne(_ db: Database) throws -> Self? {
    try Self.all.fetchOne(db)
  }

  static func save(_ position: LogPosition, in db: Database) throws {
    try Self.upsert { Self(id: 1, logID: position.logID, sequence: position.sequence) }.execute(db)
  }

  static func createTable(_ db: Database) throws {
    try #sql(
      """
      CREATE TABLE "syncPosition" (
        "id" INTEGER PRIMARY KEY CHECK ("id" = 1),
        "logID" TEXT NOT NULL,
        "sequence" INTEGER NOT NULL
      ) STRICT
      """
    )
    .execute(db)
  }
}
