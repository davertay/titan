import ClientProtocol
import Foundation
import Logging
import ServiceLifecycle

/// The one place that picks each implementation.
public struct Daemon: Service {
  public static let version = "0.1.0"
  public static let hostExecutableVariable = HostExecutable.variable

  private let services: [any Service]
  private let logger: Logger

  /// Logs a warning if there is no host to launch, and then refuses to start sessions.
  ///
  /// - Parameters:
  ///   - environment: Says where the host is. Hosts inherit it, except for variables starting with `TITAN_`.
  ///   - onRunning: Called with the port once clients and hosts can connect.
  public init(
    settings: ConnectionSettings,
    environment: [String: String],
    logger: Logger,
    onRunning: @escaping @Sendable (Int) async -> Void = { _ in }
  ) {
    let hostTokens = InMemoryHostTokenStore()
    let port = ListeningPort()
    let launcher: any AgentSessionLaunching
    do {
      let provisioner = LocalProcessProvisioner(
        executable: try HostExecutable(environment: environment, daemon: Bundle.main.executableURL),
        environment: environment,
        port: port,
        logger: logger
      )
      launcher = HostSessionLauncher(tokens: hostTokens, provisioner: provisioner, logger: logger)
    } catch {
      logger.warning("Can't start sessions", metadata: ["reason": "\(error.localizedDescription)"])
      launcher = UnavailableSessionLauncher(error: error)
    }
    self.init(settings: settings, hostTokens: hostTokens, launcher: launcher, logger: logger) {
      port.set($0)
      await onRunning($0)
    }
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
    let requests = UnansweredRequests()
    // Services stop in reverse order: clients stay connected until they have the errors of the turns that shutdown fails.
    self.services = [
      ConnectionServer(
        port: settings.port,
        clientAuthorizer: SharedTokenAuthorizer(token: settings.token),
        hostTokens: hostTokens,
        connections: connections,
        clientHandler: ClientRequestHandler(
          status: ProcessStatusReporter(version: Self.version, connections: connections),
          sessions: sessions
        ),
        requests: requests,
        logger: logger,
        onRunning: onRunning
      ),
      requests,
      sessions,
    ]
  }

  /// Runs until the surrounding service group shuts down.
  public func run() async throws {
    try await ServiceGroup(services: services, logger: logger).run()
  }
}
