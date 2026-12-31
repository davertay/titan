import ClientProtocol
import Logging
import ServiceLifecycle

/// The whole daemon. This is the one place that picks each implementation.
public struct Daemon: Service {
  public static let version = "0.1.0"

  private let services: [any Service]
  private let logger: Logger

  /// - Parameter onRunning: Called with the port once clients and hosts can connect.
  public init(settings: ConnectionSettings, logger: Logger, onRunning: @escaping @Sendable (Int) async -> Void = { _ in }) {
    self.init(settings: settings, hostTokens: InMemoryHostTokenStore(), logger: logger, onRunning: onRunning)
  }

  init(
    settings: ConnectionSettings,
    hostTokens: any HostTokenStoring,
    logger: Logger,
    onRunning: @escaping @Sendable (Int) async -> Void
  ) {
    let connections = ConnectionCounter()
    self.logger = logger
    self.services = [
      ConnectionServer(
        port: settings.port,
        clientAuthorizer: SharedTokenAuthorizer(token: settings.token),
        hostTokens: hostTokens,
        connections: connections,
        clientHandler: ClientRequestHandler(status: ProcessStatusReporter(version: Self.version, connections: connections)),
        logger: logger,
        onRunning: onRunning
      )
    ]
  }

  /// Runs until the surrounding service group shuts down.
  public func run() async throws {
    try await ServiceGroup(services: services, logger: logger).run()
  }
}
