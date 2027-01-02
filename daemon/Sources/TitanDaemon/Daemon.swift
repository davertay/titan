import ClientProtocol
import DaemonEvents
import DaemonStore
import Foundation
import Logging
import ServiceLifecycle

/// The one place that picks each implementation.
public struct Daemon: Service {
  public static let version = "0.1.0"
  public static let hostExecutableVariable = HostExecutable.variable

  /// Every type of event that the daemon's features append.
  private static let eventTypes: [any DaemonEvent.Type] = []

  /// The handler for every type of command that the daemon's features define.
  private static let commandHandlers: [any CommandHandler] = []

  private let database: DaemonDatabase
  private let restored: [HostSession]
  private let sessions: RunningSessions
  private let hostChannels = OpenHostChannels()
  private let services: [any Service]
  private let logger: Logger

  /// Restores the sessions in the database, whose hosts can reconnect only if the daemon uses the same port as before.
  /// Logs a warning if there is no host to launch, and then refuses to start sessions. Throws if the name of an event type or a command is already taken.
  ///
  /// - Parameters:
  ///   - database: Closed when the daemon stops.
  ///   - environment: Says where the host is. Hosts inherit it, except for variables starting with `TITAN_`.
  ///   - onRunning: Called with the port once clients and hosts can connect.
  public init(
    settings: ConnectionSettings,
    database: DaemonDatabase,
    environment: [String: String],
    logger: Logger,
    onRunning: @escaping @Sendable (Int) async -> Void = { _ in }
  ) throws {
    let hostTokens = InMemoryHostTokenStore()
    let store = HostMessageStore(database: database)
    let sessions = HostSessionFactory(tokens: hostTokens, store: store, logger: logger)
    let restored = try HostSessionRestorer(sessions: sessions, store: store).restore()
    let port = ListeningPort()
    let launcher: any AgentSessionLaunching
    do {
      let provisioner = LocalProcessProvisioner(
        executable: try HostExecutable(environment: environment, daemon: Bundle.main.executableURL),
        environment: environment,
        port: port
      )
      launcher = HostSessionLauncher(sessions: sessions, provisioner: provisioner)
    } catch {
      logger.warning("Can't start sessions", metadata: ["reason": "\(error.localizedDescription)"])
      launcher = UnavailableSessionLauncher(error: error)
    }
    try self.init(settings: settings, database: database, hostTokens: hostTokens, launcher: launcher, restored: restored, logger: logger) {
      port.set($0)
      await onRunning($0)
    }
  }

  init(
    settings: ConnectionSettings,
    database: DaemonDatabase,
    eventTypes: [any DaemonEvent.Type] = Self.eventTypes,
    commandHandlers: [any CommandHandler] = Self.commandHandlers,
    hostTokens: any HostTokenStoring,
    launcher: any AgentSessionLaunching,
    restored: [HostSession] = [],
    logger: Logger,
    onRunning: @escaping @Sendable (Int) async -> Void
  ) throws {
    let eventLog = try EventLog(database: database, types: eventTypes)
    let commands = try CommandRunner(eventLog: eventLog, handlers: commandHandlers)
    let connections = ConnectionCounter()
    let sessions = RunningSessions(launcher: launcher, restored: restored)
    self.database = database
    self.restored = restored
    self.sessions = sessions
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
          sessions: sessions,
          commands: commands,
          logger: logger
        ),
        requests: requests,
        hostChannels: hostChannels,
        logger: logger,
        onRunning: onRunning
      ),
      requests,
      hostChannels,
      sessions,
    ]
  }

  /// Makes the coming shutdown leave the sessions and their hosts running, so that the next daemon can carry on with them.
  /// Otherwise it ends every session and stops its host.
  public func prepareToRestart() async {
    hostChannels.prepareToRestart()
    await sessions.prepareToRestart()
  }

  /// Runs until the surrounding service group shuts down.
  public func run() async throws {
    defer {
      do {
        try database.close()
      } catch {
        logger.error("Can't close the database", metadata: ["reason": "\(error.localizedDescription)"])
      }
    }
    for session in restored { await session.waitForReturn() }
    try await ServiceGroup(services: services, logger: logger).run()
  }
}
