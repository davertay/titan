import Foundation

/// The compiled Harness Host.
struct HostExecutable: Hashable, Sendable {
  static let variable = "TITAN_HOST_EXECUTABLE"
  static let fileName = "harness-host"

  let url: URL

  /// The variable takes priority. A bad value is an error, even if there is also a host next to the daemon.
  init(environment: [String: String], daemon: URL?) throws(HostExecutableError) {
    if let path = environment[Self.variable], !path.isEmpty {
      url = URL(filePath: path)
      guard Self.isExecutableFile(url) else { throw .unusable(path: path) }
    } else {
      guard let folder = daemon?.resolvingSymlinksInPath().deletingLastPathComponent() else { throw .missing }
      url = folder.appending(path: Self.fileName, directoryHint: .notDirectory)
      guard Self.isExecutableFile(url) else { throw .missing }
    }
  }

  private static func isExecutableFile(_ url: URL) -> Bool {
    let isFile = (try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey]))?.isRegularFile == true
    return isFile && FileManager.default.isExecutableFile(atPath: url.path(percentEncoded: false))
  }
}

enum HostExecutableError: Error, Hashable, LocalizedError {
  case missing
  case unusable(path: String)

  var errorDescription: String? {
    switch self {
    case .missing:
      """
      This daemon has no Harness Host to launch. Set \(HostExecutable.variable) to the path of the compiled host, \
      then restart the daemon.
      """
    case .unusable(let path):
      "\(HostExecutable.variable) must be the path of the compiled Harness Host, but there is no executable file at \"\(path)\"."
    }
  }
}
