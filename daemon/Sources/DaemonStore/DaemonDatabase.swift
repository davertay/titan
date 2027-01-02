import Foundation
import SQLiteData

/// The daemon's open database. No other daemon can open the same file until this one is closed or its process ends.
public final class DaemonDatabase: Sendable {
  let writer: any DatabaseWriter
  let logGrowth = LogGrowth()
  private let lock: FileLock

  /// Opens and migrates the database, and creates it if needed. Never deletes or replaces a file that it can't use.
  public convenience init(file: DatabaseFile) throws(DaemonDatabaseError) {
    try self.init(file: file, migrator: .daemon)
  }

  init(file: DatabaseFile, migrator: DatabaseMigrator) throws(DaemonDatabaseError) {
    let isNewer: Bool
    do {
      try file.createIfMissing()
      // Every link to the file must lead to the same lock.
      let path = file.url.resolvingSymlinksInPath().path(percentEncoded: false)
      // The lock has its own file because SQLite's locks on the database would conflict with it.
      guard let lock = try FileLock(path: path + ".lock") else { throw DaemonDatabaseError.inUse(path: file.path) }
      self.lock = lock
      // SQLiteData's `defaultDatabase(path:)` ignores the path in tests.
      writer = try DatabasePool(path: path)
      // GRDB's default can lose the last commits in a power cut, and their sequence numbers would then be given to other events.
      try writer.writeWithoutTransaction { db in
        try db.execute(sql: "PRAGMA synchronous = FULL; PRAGMA fullfsync = ON")
      }
      isNewer = try writer.read(migrator.hasBeenSuperseded)
    } catch let error as DaemonDatabaseError {
      throw error
    } catch {
      throw .notOpened(path: file.path, reason: error.localizedDescription)
    }

    guard !isNewer else { throw .newerVersion(path: file.path) }
    do {
      try migrator.migrate(writer)
    } catch {
      throw .notMigrated(path: file.path, reason: error.localizedDescription)
    }
  }

  /// Lets another daemon open the file. This one can't be used afterwards.
  public func close() throws {
    try writer.close()
    lock.release()
  }
}
