import ClientProtocol
import DaemonEvents
import DaemonStore
import Foundation
import Logging
import ServiceLifecycle

@testable import TitanDaemon

let testToken = ClientToken(rawValue: "correct-token")!
let testHostToken = HostToken(rawValue: "host-token")!
let noOpLogger = Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }

extension HostToken {
  var hash: HostTokenHash { HostTokenHash(of: self) }
}

/// Runs a daemon on a free port for the length of `body`, then shuts it down and waits for it to stop.
/// Without a database file, uses a throwaway one.
/// - Parameter isRestart: Whether the shutdown leaves the sessions to the next daemon.
func withDaemon<Result: Sendable>(
  databaseFile: DatabaseFile? = nil,
  eventTypes: [any DaemonEvent.Type] = [],
  commandHandlers: [any CommandHandler] = [],
  hostTokens: any HostTokenStoring = InMemoryHostTokenStore(),
  launcher: any AgentSessionLaunching = FakeSessionLauncher(),
  isRestart: Bool = false,
  logger: Logger = noOpLogger,
  _ body: (Int) async throws -> Result
) async throws -> Result {
  try await withRunningDaemon(databaseFile: databaseFile, isRestart: isRestart, logger: logger) { settings, database, onRunning in
    try Daemon(
      settings: settings,
      database: database,
      eventTypes: eventTypes,
      commandHandlers: commandHandlers,
      hostTokens: hostTokens,
      launcher: launcher,
      logger: logger,
      onRunning: onRunning
    )
  } body: { port in
    try await body(port)
  }
}

/// Like the other `withDaemon`, for a daemon that launches the host its environment names.
func withDaemon<Result: Sendable>(
  environment: [String: String],
  databaseFile: DatabaseFile? = nil,
  logger: Logger,
  _ body: (Int) async throws -> Result
) async throws -> Result {
  try await withRunningDaemon(databaseFile: databaseFile, logger: logger) { settings, database, onRunning in
    try Daemon(settings: settings, database: database, environment: environment, logger: logger, onRunning: onRunning)
  } body: { port in
    try await body(port)
  }
}

/// `makeDaemon` must use the settings, database and callback it is given.
private func withRunningDaemon<Result: Sendable>(
  databaseFile: DatabaseFile? = nil,
  isRestart: Bool = false,
  logger: Logger,
  makeDaemon: (ConnectionSettings, DaemonDatabase, @escaping @Sendable (Int) async -> Void) throws -> Daemon,
  body: (Int) async throws -> Result
) async throws -> Result {
  let (ports, continuation) = AsyncStream<Int>.makeStream()
  let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  defer { try? FileManager.default.removeItem(at: folder) }
  let database = try DaemonDatabase(file: databaseFile ?? DatabaseFile(url: folder.appending(path: "daemon.sqlite")))
  let daemon = try makeDaemon(ConnectionSettings(port: 0, token: testToken), database) { continuation.yield($0) }
  let group = ServiceGroup(services: [daemon], logger: logger)
  let running = Task {
    defer { continuation.finish() }
    try await group.run()
  }
  guard let port = await ports.first(where: { _ in true }) else {
    try await running.value
    throw CancellationError()
  }

  do {
    let result = try await body(port)
    if isRestart { await daemon.prepareToRestart() }
    await group.triggerGracefulShutdown()
    try await running.value
    return result
  } catch {
    await group.triggerGracefulShutdown()
    try await running.value
    throw error
  }
}
