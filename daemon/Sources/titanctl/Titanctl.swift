import ArgumentParser
import ClientProtocol
import DaemonClient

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
    subcommands: [Status.self]
  )
}

struct Status: AsyncParsableCommand {
  static let configuration = CommandConfiguration(abstract: "Print the daemon's version, PID, uptime and connection counts.")

  func run() async throws {
    let client = try await DaemonClient.connect()
    let status = try await client.status()
    await client.close()
    print(StatusText(status))
  }
}
