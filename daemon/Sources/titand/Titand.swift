import ArgumentParser
import ClientProtocol
import Foundation
import Logging
import ServiceLifecycle
import TitanDaemon

@main
struct Titand: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "titand",
    abstract: "Run the Titan daemon in the foreground.",
    discussion: """
      Environment:
        \(ConnectionSettings.tokenVariable)  The token clients must present. Required without --generate-token.
        \(ConnectionSettings.portVariable)          The port to listen on. Default: \(ConnectionSettings.defaultPort).
      """,
    version: Daemon.version
  )

  @Flag(help: "If \(ConnectionSettings.tokenVariable) isn't set, use the token in \(ClientTokenFile.standard.path), and create it if needed.")
  var generateToken = false

  func run() async throws {
    let settings = try ConnectionSettings.forDaemon(environment: ProcessInfo.processInfo.environment, generateToken: generateToken)
    let logger = Logger(label: "titand")
    let group = ServiceGroup(
      services: [Daemon(settings: settings, logger: logger)],
      gracefulShutdownSignals: [.sigint, .sigterm],
      logger: logger
    )
    try await group.run()
  }
}
