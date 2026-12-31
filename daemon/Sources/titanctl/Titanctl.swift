import ArgumentParser
import ClientProtocol
import DaemonClient
import Foundation

@main
struct Titanctl: AsyncParsableCommand {
  static let configuration = CommandConfiguration(
    commandName: "titanctl",
    abstract: "Control the Titan daemon.",
    discussion: """
      Environment:
        \(ConnectionSettings.tokenVariable)  The daemon's token. Default: the token titand --generate-token created.
        \(ConnectionSettings.portVariable)          The daemon's port. Default: \(ConnectionSettings.defaultPort).
      """,
    subcommands: [Prompt.self, Status.self]
  )
}

struct Status: AsyncParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Print the daemon's version, PID, uptime and connection counts.")

  @Flag(help: "Print the status as JSON.")
  var json = false

  func run() async throws {
    let client = try await DaemonClient.connect()
    let status = try await client.status()
    await client.close()
    print(json ? try Self.jsonText(status) : StatusText(status).description)
  }

  private static func jsonText(_ status: DaemonStatus) throws -> String {
    let encoder = JSONEncoder()
    encoder.outputFormatting = [.prettyPrinted, .sortedKeys, .withoutEscapingSlashes]
    return String(decoding: try encoder.encode(status), as: UTF8.self)
  }
}
