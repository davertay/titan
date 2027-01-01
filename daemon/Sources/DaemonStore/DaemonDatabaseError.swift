import Foundation

public enum DaemonDatabaseError: Error, Hashable, LocalizedError {
  case inUse(path: String)
  case newerVersion(path: String)
  case notMigrated(path: String, reason: String)
  case notOpened(path: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .inUse(let path):
      "Another daemon is using the database \(path). Stop it, or set \(DatabaseFile.variable) to a different file."
    case .newerVersion(let path):
      "The database \(path) was written by a newer version of Titan. Update Titan, or set \(DatabaseFile.variable) to a different file."
    case .notMigrated(let path, let reason):
      "Can't update the database \(path) for this version of Titan: \(reason)"
    case .notOpened(let path, let reason):
      "Can't open the database \(path): \(reason)"
    }
  }
}
