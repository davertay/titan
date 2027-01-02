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

  migrator.registerSharedMigrations()
  try migrator.migrate(database)
}
