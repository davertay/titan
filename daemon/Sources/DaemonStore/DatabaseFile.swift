import Foundation

/// Where the daemon keeps its database.
public struct DatabaseFile: Hashable, Sendable {
  public static let variable = "TITAN_DATABASE"
  public static let standard = Self(url: .applicationSupportDirectory.appending(path: "Titan/daemon.sqlite", directoryHint: .notDirectory))

  public let url: URL

  public init(url: URL) {
    self.url = url
  }

  public init(environment: [String: String]) {
    if let path = environment[Self.variable], !path.isEmpty {
      self.init(url: URL(filePath: path, directoryHint: .notDirectory))
    } else {
      self = .standard
    }
  }

  public var path: String { url.path(percentEncoded: false) }

  /// Creates an empty file, private to the user, if there is none. SQLite gives its `-wal` and `-shm` files the same permissions.
  func createIfMissing() throws {
    guard !FileManager.default.fileExists(atPath: path) else { return }
    let folder = url.deletingLastPathComponent()
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
    let descriptor = open(path, O_CREAT | O_WRONLY | O_CLOEXEC, 0o600)
    guard descriptor >= 0 else { throw currentPOSIXError() }
    close(descriptor)
  }
}
