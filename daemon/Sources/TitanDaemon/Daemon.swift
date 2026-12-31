import ClientProtocol
import Logging
import ServiceLifecycle

/// The whole daemon. This is the one place that picks each implementation.
public struct Daemon: Service {
  public static let version = "0.1.0"

  private let services: [any Service]
  private let logger: Logger

  /// - Parameter onRunning: Called with the port once clients can connect.
  public init(settings: ConnectionSettings, logger: Logger, onRunning: @escaping @Sendable (Int) async -> Void = { _ in }) {
    self.logger = logger
    self.services = [
      ClientServer(
        port: settings.port,
        authorizer: SharedTokenAuthorizer(token: settings.token),
        handler: ClientRequestHandler(status: ProcessStatusReporter(version: Self.version)),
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
