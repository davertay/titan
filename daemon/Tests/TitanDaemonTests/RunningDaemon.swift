import ClientProtocol
import Logging
import ServiceLifecycle

@testable import TitanDaemon

let testToken = ClientToken(rawValue: "correct-token")!
let testHostToken = HostToken(rawValue: "host-token")!
let noOpLogger = Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }

/// Runs a daemon on a free port for the length of `body`, then shuts it down and waits for it to stop.
func withDaemon<Result: Sendable>(
  hostTokens: any HostTokenStoring = InMemoryHostTokenStore(),
  launcher: any AgentSessionLaunching = FakeSessionLauncher(),
  logger: Logger = noOpLogger,
  _ body: (Int) async throws -> Result
) async throws -> Result {
  try await withRunningDaemon(logger: logger) { settings, onRunning in
    Daemon(settings: settings, hostTokens: hostTokens, launcher: launcher, logger: logger, onRunning: onRunning)
  } body: { port in
    try await body(port)
  }
}

/// Like the other `withDaemon`, for a daemon that launches the host its environment names.
func withDaemon<Result: Sendable>(
  environment: [String: String],
  logger: Logger,
  _ body: (Int) async throws -> Result
) async throws -> Result {
  try await withRunningDaemon(logger: logger) { settings, onRunning in
    Daemon(settings: settings, environment: environment, logger: logger, onRunning: onRunning)
  } body: { port in
    try await body(port)
  }
}

/// `makeDaemon` must use the settings and callback it is given.
private func withRunningDaemon<Result: Sendable>(
  logger: Logger,
  makeDaemon: (ConnectionSettings, @escaping @Sendable (Int) async -> Void) -> Daemon,
  body: (Int) async throws -> Result
) async throws -> Result {
  let (ports, continuation) = AsyncStream<Int>.makeStream()
  let daemon = makeDaemon(ConnectionSettings(port: 0, token: testToken)) { continuation.yield($0) }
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
    await group.triggerGracefulShutdown()
    try await running.value
    return result
  } catch {
    await group.triggerGracefulShutdown()
    try await running.value
    throw error
  }
}
