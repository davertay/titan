import ArgumentParser
import ClientProtocol
import DaemonStore
import Foundation
import Logging
import ServiceLifecycle
import TitanDaemon
import UnixSignals

@main
struct Titand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "titand",
    abstract: "Run the Titan daemon in the foreground.",
    discussion: """
      SIGINT (Ctrl-C) ends every session. SIGTERM leaves them running for the next titand.

      Environment:
        \(ConnectionSettings.tokenVariable)     The token clients must present. Required without --generate-token.
        \(ConnectionSettings.portVariable)             The port to listen on. Default: \(ConnectionSettings.defaultPort).
        \(Daemon.hostExecutableVariable)  The compiled Harness Host. Default: harness-host next to titand.
        \(DatabaseFile.variable)         The database file. Default: \(DatabaseFile.standard.path).
      """,
    version: Daemon.version
  )

  @Flag(help: "If \(ConnectionSettings.tokenVariable) isn't set, use the token in \(ClientTokenFile.standard.path), and create it if needed.")
  var generateToken = false

  func run() async throws {
    DaemonLog.bootstrap()
    let environment = ProcessInfo.processInfo.environment
    let settings = try ConnectionSettings.forDaemon(environment: environment, generateToken: generateToken)
    let database = try DaemonDatabase(file: DatabaseFile(environment: environment))
    let logger = Logger(label: "titand")
    let daemon = try Daemon(settings: settings, database: database, environment: environment, logger: logger)
    let group = ServiceGroup(services: [daemon], logger: logger)
    let signals = await UnixSignalsSequence(trapping: .sigint, .sigterm)
    let stopping = Task {
      for await signal in signals {
        logger.info("Stopping", metadata: ["signal": "\(signal)"])
        if signal == .sigterm { await daemon.prepareToRestart() }
        return await group.triggerGracefulShutdown()
      }
    }
    defer { stopping.cancel() }
    try await group.run()
  }
}
