import ClientProtocol
import DaemonClient
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

/// Uses the compiled Harness Host with its echo driver.
@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct RoundTripTests {
  @Test
  func promptsInOneSessionShareHostProcess() async throws {
    let port = try freePort()
    let environment = testEnvironment(port: port).merging(["TITAN_HOST_EXECUTABLE": try compiledHost().path]) { $1 }
    let titand = try await startTitand(port: port, environment: environment)

    let first = try Executable("titanctl", ["prompt", "hi"], environment: testEnvironment(port: port))
    #expect(await first.exitStatus() == 0)
    let firstOutput = first.output()
    #expect(firstOutput.stdout == "hi\n")
    let sessionID = try #require(firstOutput.stderr.wholeMatch(of: /Session: (\S+)\n/)?.1)
    let hosts = try childProcesses(of: titand.pid)
    #expect(hosts.count == 1)

    let second = try Executable("titanctl", ["prompt", "--session", String(sessionID), "hi  again"], environment: testEnvironment(port: port))
    #expect(await second.exitStatus() == 0)
    #expect(second.output().stdout == "hi  again\n")
    #expect(try childProcesses(of: titand.pid) == hosts)
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    #expect(try await client.status().hosts == 1)

    let host = try #require(hosts.first)
    let arguments = try run("/bin/ps", "-ww", "-o", "command=", "-p", host)
    let argumentsAndEnvironment = try run("/bin/ps", "-E", "-ww", "-o", "command=", "-p", host)
    let hostToken = try #require(argumentsAndEnvironment.firstMatch(of: /TITAN_HOST_TOKEN=(\S+)/)?.1)
    #expect(arguments.contains(sessionID))
    #expect(!arguments.contains(hostToken))
    #expect(!argumentsAndEnvironment.contains(testToken.rawValue))
    #expect(!argumentsAndEnvironment.contains("TITAN_CLIENT_TOKEN"))

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    let log = titand.output().all
    #expect(log.contains(sessionID))
    #expect(!log.contains(hostToken))
    #expect(!log.contains(testToken.rawValue))
  }

  @Test
  func hostDialsPortActuallyBound() async throws {
    let environment = ["TITAN_HOST_EXECUTABLE": try compiledHost().path]
    let log = LogRecorder()
    try await withRunningDaemon(logger: log.logger) { settings, onRunning in
      Daemon(settings: settings, environment: environment, logger: log.logger, onRunning: onRunning)
    } body: { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let sessionID = try await client.startSession()
      #expect(try await client.sendPrompt("hi", sessionID: sessionID).reduce("", +) == "hi")
    }
  }

  @Test
  func killingHostFailsOnlyItsOwnSession() async throws {
    let log = LogRecorder()
    let environment = ["TITAN_HOST_EXECUTABLE": try compiledHost().path]
    try await withRunningDaemon(logger: log.logger) { settings, onRunning in
      Daemon(settings: settings, environment: environment, logger: log.logger, onRunning: onRunning)
    } body: { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let doomed = try await client.startSession()
      let pid = try #require(log.text.firstMatch(of: /"pid": (\d+)/).flatMap { Int32($0.1) })
      let other = try await client.startSession()
      let otherPrompt = String(repeating: "word ", count: 50)
      async let otherReply = client.sendPrompt(otherPrompt, sessionID: other).reduce("", +)

      // The echo would take longer than the suite's time limit, so only a failure can end the turn.
      let code = await failure(of: client.sendPrompt(String(repeating: "a ", count: 8000), sessionID: doomed)) { kill(pid, SIGKILL) }
      #expect(code == .turnFailed)
      #expect(await failure(of: client.sendPrompt("again", sessionID: doomed)) == .unknownSession)

      #expect(try await otherReply == otherPrompt)
      try await log.waitFor("The host was killed by signal 9.")
      #expect(!processExists(pid))
      #expect(log.text.matches(of: /Session ended.*/).filter { $0.output.contains(doomed) }.count == 1)
      #expect(try await client.status().hosts == 1)
    }
  }

  @Test
  func hostThatExitsAtLaunchGivesExitCode() async throws {
    let script = try HostScript("echo 'out of ink' >&2; exit 3")
    let port = try freePort()
    let environment = testEnvironment(port: port).merging(["TITAN_HOST_EXECUTABLE": script.url.path]) { $1 }
    let titand = try await startTitand(port: port, environment: environment)

    let titanctl = try Executable("titanctl", ["prompt", "hi"], environment: testEnvironment(port: port))
    #expect(await titanctl.exitStatus() == 1)
    let output = titanctl.output()
    #expect(output.stdout.isEmpty)
    #expect(output.stderr.contains("(launchFailed)"))
    #expect(output.stderr.contains("(see the daemon's log): The host exited with code 3."))
    #expect(!output.all.contains("out of ink"))

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    let log = titand.output().all
    #expect(log.contains("out of ink"))
    #expect(log.contains(/Session ended.*The host exited with code 3\./) || log.contains(/The host exited with code 3\..*Session ended/))
  }

  @Test
  func stderrOfHostReachesDaemonLogWithSessionID() async throws {
    // An unknown driver makes the real host print an error and exit.
    let script = try HostScript(#"exec '\#(compiledHost().path)' "$1" "$2" "$3" "$4" --driver missing"#)
    let log = LogRecorder()
    let environment = ["TITAN_HOST_EXECUTABLE": script.url.path]
    try await withRunningDaemon(logger: log.logger) { settings, onRunning in
      Daemon(settings: settings, environment: environment, logger: log.logger, onRunning: onRunning)
    } body: { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let error = await #expect(throws: DaemonClientError.self) { try await client.startSession() }
      #expect(error?.localizedDescription.contains("The host exited with code 2.") == true)
      try await log.waitFor(#"unknown driver "missing""#)
    }
    let line = try #require(log.text.split(separator: "\n").first { $0.contains("unknown driver") })
    #expect(line.contains(/"session": [0-9A-F-]{36}/))
  }

  /// Returns the code of the error that ends the reply, or `nil` if it ends in another way.
  private func failure(of reply: some AsyncSequence<String, any Error>, onText: () -> Void = {}) async -> ErrorCode? {
    do {
      for try await _ in reply { onText() }
    } catch DaemonClientError.refused(let code, _) {
      return code
    } catch {}
    return nil
  }

  private func childProcesses(of pid: Int32) throws -> [String] {
    try run("/usr/bin/pgrep", "-P", "\(pid)").split(separator: "\n").map(String.init)
  }

  private func run(_ path: String, _ arguments: String...) throws -> String {
    let process = Process()
    let stdout = Pipe()
    process.executableURL = URL(filePath: path)
    process.arguments = arguments
    process.standardOutput = stdout
    try process.run()
    let output = stdout.fileHandleForReading.readDataToEndOfFile()
    process.waitUntilExit()
    return String(decoding: output, as: UTF8.self)
  }
}
