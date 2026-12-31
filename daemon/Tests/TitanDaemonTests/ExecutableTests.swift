import ClientProtocol
import CustomDump
import DaemonClient
import DependenciesTestSupport
import Foundation
import Testing
import TitanDaemon

@testable import titanctl

@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct ExecutableTests {
  @Test
  func statusPrintsEveryField() async throws {
    let port = try await freePort()
    let titand = try await startTitand(port: port)
    let titanctl = try Executable("titanctl", ["status"], environment: environment(port: port))
    #expect(await titanctl.exitStatus() == 0)
    let output = titanctl.output().stdout
    #expect(output.contains("Version   \(Daemon.version)\n"))
    #expect(output.contains("PID       \(titand.pid)\n"))
    #expect(output.contains(/Uptime    \d+s\n/))
    #expect(output.contains("Clients   1\n"))
    #expect(output.contains("Hosts     0\n"))

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    #expect(!titand.output().all.contains(testToken.rawValue))
  }

  @Test
  func statusPrintsOnlyJSON() async throws {
    let port = try await freePort()
    let titand = try await startTitand(port: port)
    let titanctl = try Executable("titanctl", ["status", "--json"], environment: environment(port: port))
    #expect(await titanctl.exitStatus() == 0)
    let output = titanctl.output()
    #expect(output.stderr.isEmpty)
    let status = try JSONDecoder().decode(DaemonStatus.self, from: Data(output.stdout.utf8))
    expectNoDifference(status, DaemonStatus(version: Daemon.version, pid: Int(titand.pid), uptime: status.uptime, clients: 1, hosts: 0))
  }

  @Test(arguments: [["status"], ["status", "--json"]])
  func statusReportsUnreachableDaemon(arguments: [String]) async throws {
    // Port 1 is reserved, so nothing listens on it.
    try await expectFailure(arguments, environment: environment(port: 1), message: "Can't reach the Titan daemon on port 1.")
  }

  @Test(arguments: [["status"], ["status", "--json"]])
  func statusReportsRefusedToken(arguments: [String]) async throws {
    try await withDaemon { port in
      let environment = ["TITAN_PORT": "\(port)", "TITAN_CLIENT_TOKEN": "wrong-token"]
      try await expectFailure(arguments, environment: environment, message: "The Titan daemon refused the token.")
    }
  }

  @Test(arguments: [["status"], ["status", "--json"]])
  func statusReportsDroppedConnection(arguments: [String]) async throws {
    let server = try DroppingServer()
    let port = try await server.start()
    try await expectFailure(arguments, environment: environment(port: port), message: "The Titan daemon closed the connection before it replied.")
    #expect(server.receivedMessages == 1)
  }

  @Test(arguments: [SIGINT, SIGTERM])
  func signalStopsTitandWhileClientIsConnected(signal: Int32) async throws {
    let port = try await freePort()
    let titand = try await startTitand(port: port)
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    _ = try await client.status()

    titand.signal(signal)
    #expect(await titand.exitStatus() == 0)
    await #expect(throws: DaemonClientError.self) { try await client.status() }
  }

  @Test
  func newlyStartedTitandRefusesHosts() async throws {
    let port = try await freePort()
    let titand = try await startTitand(port: port)
    for token in [testToken.rawValue, testHostToken.rawValue] {
      #expect(await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(token)") == 401)
    }
    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
  }

  @Test
  func generatedTokenWorksAcrossRestarts() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let tokenFile = ClientTokenFile(url: home.appending(path: "Library/Application Support/Titan/client-token"))
    var tokens: Set<ClientToken> = []

    for _ in 1...2 {
      let port = try await freePort()
      let environment = ["TITAN_PORT": "\(port)", "CFFIXED_USER_HOME": home.path]
      let titand = try await startTitand(["--generate-token"], port: port, environment: environment)
      let token = try #require(try tokenFile.read())
      tokens.insert(token)

      let titanctl = try Executable("titanctl", ["status"], environment: environment)
      #expect(await titanctl.exitStatus() == 0)
      let status = titanctl.output().all
      #expect(status.contains("PID       \(titand.pid)\n"))
      #expect(!status.contains(token.rawValue))

      titand.signal(SIGTERM)
      #expect(await titand.exitStatus() == 0)
      #expect(!titand.output().all.contains(token.rawValue))
    }
    #expect(tokens.count == 1)
  }

  @Test
  func titandRequiresToken() async throws {
    let titand = try Executable("titand", environment: [:])
    #expect(await titand.exitStatus() != 0)
    let output = titand.output().stderr
    #expect(output.contains("TITAN_CLIENT_TOKEN"))
    #expect(output.contains("--generate-token"))
  }

  @Test
  func titandReportsPortInUse() async throws {
    try await withDaemon { port in
      let titand = try Executable("titand", environment: environment(port: port))
      #expect(await titand.exitStatus() != 0)
      let output = titand.output().stderr
      #expect(output.contains("\(port)"))
      #expect(output.contains("TITAN_PORT"))
    }
  }

  @Test(arguments: [
    (0, "0s"),
    (192, "3m 12s"),
    (93_784, "1d 2h 3m 4s"),
  ])
  func formatsUptime(seconds: Int, text: String) {
    let status = DaemonStatus(version: "0.1.0", pid: 1, uptime: seconds, clients: 1, hosts: 0)
    #expect(StatusText(status).description.contains("Uptime    \(text)\n"))
  }

  private func expectFailure(_ arguments: [String], environment: [String: String], message: String) async throws {
    let titanctl = try Executable("titanctl", arguments, environment: environment)
    #expect(await titanctl.exitStatus() == 1)
    let output = titanctl.output()
    #expect(output.stdout.isEmpty)
    #expect(output.stderr.hasPrefix("Error: \(message)"))
  }

  private func environment(port: Int) -> [String: String] {
    ["TITAN_PORT": "\(port)", "TITAN_CLIENT_TOKEN": testToken.rawValue]
  }

  private func freePort() async throws -> Int {
    try await withDaemon { $0 }
  }

  private func startTitand(_ arguments: [String] = [], port: Int, environment: [String: String]? = nil) async throws -> Executable {
    let titand = try Executable("titand", arguments, environment: environment ?? self.environment(port: port))
    while titand.isRunning {
      if let connection = tcpConnection(to: "127.0.0.1", port: port) {
        close(connection)
        return titand
      }
      try await Task.sleep(for: .milliseconds(20))
    }
    Issue.record("titand stopped early: \(titand.output().all)")
    throw CancellationError()
  }
}

/// A built program running as a child process. It is killed if the test drops it.
/// Its home folder doesn't exist unless the environment sets one, so it can't find the user's real token file.
private final class Executable: Sendable {
  private let process = Process()
  private let stdout = Pipe()
  private let stderr = Pipe()
  private let exited: AsyncStream<Int32>

  init(_ name: String, _ arguments: [String] = [], environment: [String: String]) throws {
    process.executableURL = Bundle(for: Self.self).bundleURL.deletingLastPathComponent().appending(path: name)
    process.arguments = arguments
    let missingHome = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString).path
    process.environment = environment.merging(["CFFIXED_USER_HOME": missingHome]) { given, _ in given }
    process.standardOutput = stdout
    process.standardError = stderr
    let (exited, continuation) = AsyncStream<Int32>.makeStream()
    self.exited = exited
    process.terminationHandler = { process in
      // A process killed by a signal reports the signal number, so negate it to tell the two apart.
      continuation.yield(process.terminationReason == .exit ? process.terminationStatus : -process.terminationStatus)
      continuation.finish()
    }
    try process.run()
  }

  deinit {
    if process.isRunning { kill(process.processIdentifier, SIGKILL) }
  }

  var pid: Int32 { process.processIdentifier }
  var isRunning: Bool { process.isRunning }

  func signal(_ signal: Int32) {
    kill(process.processIdentifier, signal)
  }

  func exitStatus() async -> Int32? {
    await exited.first { _ in true }
  }

  /// What the process printed. Waits until it has exited, and can be read only once.
  func output() -> Output {
    Output(stdout: Self.text(in: stdout), stderr: Self.text(in: stderr))
  }

  private static func text(in pipe: Pipe) -> String {
    String(decoding: pipe.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
  }

  struct Output {
    var stdout: String
    var stderr: String
    var all: String { stdout + stderr }
  }
}
