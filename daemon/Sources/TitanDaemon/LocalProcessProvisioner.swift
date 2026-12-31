import ClientProtocol
import Dependencies
import Foundation
import Logging

/// Runs each host as a child process of the daemon.
struct LocalProcessProvisioner: HostProvisioning {
  private static let reservedPrefix = "TITAN_"
  private static let tokenVariable = "TITAN_HOST_TOKEN"
  private static let driver = "echo"

  private let executable: HostExecutable
  private let environment: [String: String]
  private let port: ListeningPort
  private let logger: Logger
  @Dependency(\.continuousClock)
  private var clock

  /// - Parameter environment: The daemon's own. Hosts don't get its `TITAN_` variables, because one holds the client token.
  init(executable: HostExecutable, environment: [String: String], port: ListeningPort, logger: Logger) {
    self.executable = executable
    self.environment = environment
    self.port = port
    self.logger = logger
  }

  func launch(_ credentials: HostCredentials) async throws -> any RunningHost {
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

    var hostLogger = logger
    hostLogger[metadataKey: "session"] = "\(credentials.sessionID)"
    let host: LocalHostProcess
    do {
      host = try LocalHostProcess(running: process, clock: clock, logger: hostLogger)
    } catch {
      throw HostLaunchError.notRun(path: executable.url.path(percentEncoded: false), reason: error.localizedDescription)
    }
    HostErrorLog(token: credentials.token, logger: hostLogger).drain(stderr.fileHandleForReading)
    hostLogger.info("Launched a host", metadata: ["pid": "\(host.pid)"])
    return host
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
