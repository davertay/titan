import ClientProtocol
import Foundation
import Logging

/// Runs each host as a child process of the daemon.
struct LocalProcessProvisioner: HostProvisioning {
  private static let reservedPrefix = "TITAN_"
  private static let tokenVariable = "TITAN_HOST_TOKEN"
  private static let driver = "echo"

  let executable: HostExecutable
  /// The daemon's own environment. Hosts don't get its `TITAN_` variables, because one holds the client token.
  let environment: [String: String]
  let port: ListeningPort
  let logger: Logger

  func launch(_ credentials: HostCredentials) async throws {
    guard let port = port.value else { throw HostLaunchError.notListening }
    let process = Process()
    process.executableURL = executable.url
    process.arguments = [
      "--daemon", "ws://\(ConnectionSettings.address):\(port)\(ConnectionServer.hostPath)",
      "--session", credentials.sessionID,
      "--driver", Self.driver,
    ]
    process.environment = environment.filter { !$0.key.hasPrefix(Self.reservedPrefix) }
      .merging([Self.tokenVariable: credentials.token.rawValue]) { _, token in token }
    process.standardInput = FileHandle.nullDevice
    process.standardOutput = FileHandle.nullDevice
    let stderr = Pipe()
    process.standardError = stderr
    // Until it runs, the handler's reference to the process keeps the object alive.
    process.terminationHandler = { _ in process.terminationHandler = nil }

    do {
      try process.run()
    } catch {
      process.terminationHandler = nil
      throw HostLaunchError.notRun(path: executable.url.path(percentEncoded: false), reason: error.localizedDescription)
    }
    HostErrorLog(credentials: credentials, logger: logger).drain(stderr.fileHandleForReading)
    logger.info("Launched a host", metadata: ["session": "\(credentials.sessionID)", "pid": "\(process.processIdentifier)"])
  }
}

enum HostLaunchError: Error, Hashable, LocalizedError {
  case notListening
  case notRun(path: String, reason: String)

  var errorDescription: String? {
    switch self {
    case .notListening: "The daemon isn't listening for hosts yet."
    case .notRun(let path, let reason): "Can't run the host at \"\(path)\": \(reason)"
    }
  }
}
