import ClientProtocol
import CustomDump
import DaemonClient
import DaemonStore
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon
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
    let port = try freePort()
    let titand = try await startTitand(port: port)
    let titanctl = try Executable("titanctl", ["status"], environment: testEnvironment(port: port))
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
    let port = try freePort()
    let titand = try await startTitand(port: port)
    let titanctl = try Executable("titanctl", ["status", "--json"], environment: testEnvironment(port: port))
    #expect(await titanctl.exitStatus() == 0)
    let output = titanctl.output()
    #expect(output.stderr.isEmpty)
    let status = try JSONDecoder().decode(DaemonStatus.self, from: Data(output.stdout.utf8))
    expectNoDifference(status, DaemonStatus(version: Daemon.version, pid: Int(titand.pid), uptime: status.uptime, clients: 1, hosts: 0))
  }

  @Test(arguments: [["status"], ["status", "--json"]])
  func statusReportsUnreachableDaemon(arguments: [String]) async throws {
    // Port 1 is reserved, so nothing listens on it.
    try await expectFailure(arguments, environment: testEnvironment(port: 1), message: "Can't reach the Titan daemon on port 1.")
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
    try await expectFailure(arguments, environment: testEnvironment(port: port), message: "The Titan daemon closed the connection before it finished replying.")
    #expect(server.receivedMessages == 1)
  }

  @Test(arguments: [SIGINT, SIGTERM])
  func signalStopsTitandWhileClientIsConnected(signal: Int32) async throws {
    let port = try freePort()
    let titand = try await startTitand(port: port)
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    _ = try await client.status()

    titand.signal(signal)
    #expect(await titand.exitStatus() == 0)
    await #expect(throws: DaemonClientError.self) { try await client.status() }
  }

  @Test
  func newlyStartedTitandRefusesHosts() async throws {
    let port = try freePort()
    let titand = try await startTitand(port: port)
    for token in [testToken.rawValue, testHostToken.rawValue] {
      #expect(await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(token)") == 401)
    }
    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
  }

  @Test(arguments: [nil, "/missing/harness-host"])
  func titandRunsWithoutHost(path: String?) async throws {
    let port = try freePort()
    var environment = testEnvironment(port: port)
    environment["TITAN_HOST_EXECUTABLE"] = path
    let titand = try await startTitand(port: port, environment: environment)

    let status = try Executable("titanctl", ["status"], environment: testEnvironment(port: port))
    #expect(await status.exitStatus() == 0)

    let reason = path.map { HostExecutableError.unusable(path: $0) } ?? .missing
    #expect(reason.localizedDescription.contains("TITAN_HOST_EXECUTABLE"))
    try await expectFailure(
      ["prompt", "hi"],
      environment: testEnvironment(port: port),
      message: "The Titan daemon couldn't complete the request (launchFailed): \(reason.localizedDescription)"
    )

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    let warning = titand.output().all.split(separator: "\n").first { $0.contains("warning") }
    #expect(warning?.contains("TITAN_HOST_EXECUTABLE") == true)
  }

  @Test
  func generatedTokenWorksAcrossRestarts() async throws {
    let home = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: home) }
    let tokenFile = ClientTokenFile(url: home.appending(path: "Library/Application Support/Titan/client-token"))
    var tokens: Set<ClientToken> = []

    for _ in 1...2 {
      let port = try freePort()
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
      let titand = try Executable("titand", environment: testEnvironment(port: port))
      #expect(await titand.exitStatus() != 0)
      let output = titand.output().stderr
      #expect(output.contains("\(port)"))
      #expect(output.contains("TITAN_PORT"))
    }
  }

  @Test
  func killedTitandCanRestartOnSameDatabase() async throws {
    try await withTemporaryFolder { folder in
      let database = folder.appending(path: "daemon.sqlite")
      // A host that ignores the lost connection outlives the daemon.
      let script = try HostScript(HostScript.ignoringSIGTERM)
      let port = try freePort()
      var environment = testEnvironment(port: port, host: script.url)
      environment["TITAN_DATABASE"] = database.path
      environment["PATH"] = "/usr/bin:/bin"
      let first = try await startTitand(port: port, environment: environment)
      let prompt = try Executable("titanctl", ["prompt", "hi"], environment: testEnvironment(port: port))
      var hosts: [Int32] = []
      while hosts.isEmpty {
        try await Task.sleep(for: .milliseconds(20))
        hosts = try childProcesses(of: first.pid)
      }
      defer { hosts.forEach { kill($0, SIGKILL) } }

      first.signal(SIGKILL)
      #expect(await first.exitStatus() == -SIGKILL)
      #expect(await prompt.exitStatus() == 1)
      #expect(hosts.allSatisfy(processExists))

      let secondPort = try freePort()
      environment["TITAN_PORT"] = "\(secondPort)"
      let second = try await startTitand(port: secondPort, environment: environment)
      second.signal(SIGTERM)
      #expect(await second.exitStatus() == 0)
    }
  }

  @Test
  func titandRefusesDatabaseOfRunningDaemon() async throws {
    try await withTemporaryFolder { folder in
      let database = folder.appending(path: "daemon.sqlite").path
      let port = try freePort()
      let environment = testEnvironment(port: port).merging(["TITAN_DATABASE": database]) { $1 }
      let first = try await startTitand(port: port, environment: environment)

      let second = try Executable("titand", environment: environment.merging(["TITAN_PORT": "\(try freePort())"]) { $1 })
      #expect(await second.exitStatus() == 1)
      #expect(second.output().stderr.contains("Error: \(DaemonDatabaseError.inUse(path: database).localizedDescription)"))

      first.signal(SIGTERM)
      #expect(await first.exitStatus() == 0)
    }
  }

  @Test
  func titandKeepsFileThatIsNotDatabase() async throws {
    try await withTemporaryFolder { folder in
      let file = folder.appending(path: "notes.txt")
      let contents = Data(String(repeating: "Not a database. ", count: 100).utf8)
      try contents.write(to: file)
      let environment = testEnvironment(port: try freePort()).merging(["TITAN_DATABASE": file.path]) { $1 }
      let titand = try Executable("titand", environment: environment)
      #expect(await titand.exitStatus() == 1)
      #expect(titand.output().stderr.contains("Error: Can't open the database \(file.path): "))
      #expect(try Data(contentsOf: file) == contents)
    }
  }

  @Test
  func titandCreatesDatabaseInHomeFolder() async throws {
    try await withTemporaryFolder { home in
      let port = try freePort()
      let environment = testEnvironment(port: port).merging(["CFFIXED_USER_HOME": home.path]) { $1 }
      let titand = try await startTitand(port: port, environment: environment)
      let database = home.appending(path: "Library/Application Support/Titan/daemon.sqlite").path
      #expect(FileManager.default.fileExists(atPath: database))
      titand.signal(SIGTERM)
      #expect(await titand.exitStatus() == 0)

      let help = try Executable("titand", ["--help"], environment: environment)
      #expect(await help.exitStatus() == 0)
      let text = help.output().stdout
      #expect(text.contains("TITAN_DATABASE"))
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

  private func withTemporaryFolder(_ body: (URL) async throws -> Void) async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: folder) }
    try await body(folder)
  }

  private func expectFailure(_ arguments: [String], environment: [String: String], message: String) async throws {
    let titanctl = try Executable("titanctl", arguments, environment: environment)
    #expect(await titanctl.exitStatus() == 1)
    let output = titanctl.output()
    #expect(output.stdout.isEmpty)
    #expect(output.stderr.hasPrefix("Error: \(message)"))
  }
}
