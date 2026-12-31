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
        \(ConnectionSettings.tokenVariable)  The token clients must present. Required.
        \(ConnectionSettings.portVariable)          The port to listen on. Default: \(ConnectionSettings.defaultPort).
      """,
    version: Daemon.version
  )

  func run() async throws {
    let settings = try ConnectionSettings(environment: ProcessInfo.processInfo.environment)
    let logger = Logger(label: "titand")
    let group = ServiceGroup(
      services: [Daemon(settings: settings, logger: logger)],
      gracefulShutdownSignals: [.sigint, .sigterm],
      logger: logger
    )
    try await group.run()
  }
}
