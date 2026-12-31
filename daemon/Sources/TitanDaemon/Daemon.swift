import ClientProtocol
import Logging
import ServiceLifecycle

/// The one place that picks each implementation.
public struct Daemon: Service {
  public static let version = "0.1.0"

  private let services: [any Service]
  private let logger: Logger

  /// - Parameter onRunning: Called with the port once clients and hosts can connect.
  public init(settings: ConnectionSettings, logger: Logger, onRunning: @escaping @Sendable (Int) async -> Void = { _ in }) {
    self.init(
      settings: settings,
      hostTokens: InMemoryHostTokenStore(),
      launcher: UnavailableSessionLauncher(),
      logger: logger,
      onRunning: onRunning
    )
  }

  init(
    settings: ConnectionSettings,
    hostTokens: any HostTokenStoring,
    launcher: any AgentSessionLaunching,
    logger: Logger,
    onRunning: @escaping @Sendable (Int) async -> Void
  ) {
    let connections = ConnectionCounter()
    let sessions = RunningSessions(launcher: launcher)
    self.logger = logger
    // Services stop in reverse order, so no session can start once the sessions are ending.
    self.services = [
      sessions,
      ConnectionServer(
        port: settings.port,
        clientAuthorizer: SharedTokenAuthorizer(token: settings.token),
        hostTokens: hostTokens,
        connections: connections,
        clientHandler: ClientRequestHandler(
          status: ProcessStatusReporter(version: Self.version, connections: connections),
          sessions: sessions
        ),
        logger: logger,
        onRunning: onRunning
      ),
    ]
  }

  /// Runs until the surrounding service group shuts down.
  public func run() async throws {
    try await ServiceGroup(services: services, logger: logger).run()
  }
}
