import Dependencies
import Foundation
import Logging
import Testing

@testable import TitanDaemon

/// Launches shell scripts in place of the host.
@Suite(.timeLimit(.minutes(1)))
struct LocalProcessProvisionerTests {
  private let credentials = HostCredentials(sessionID: "s1", token: .random())
  private let log = LogRecorder()
  private let clock = TestClock()

  @Test
  func passesDialBackSettings() async throws {
    try await launch(#"echo "$# arguments: $*" >&2"#)
    try await log.waitFor("6 arguments: --daemon ws://127.0.0.1:4321/host --session s1 --driver echo")
  }

  @Test
  func replacesTitanVariablesWithHostToken() async throws {
    let environment = [
      "TITAN_CLIENT_TOKEN": testToken.rawValue, "TITAN_PORT": "4321", "TITAN_DATABASE": "/daemon.sqlite", "TITAN_HOST_TOKEN": "stale",
      "TITAN_LATER": "x", "KEPT": "yes",
    ]
    try await launch(
      """
      [ ${#TITAN_HOST_TOKEN} = 64 ] && echo "has token" >&2
      /usr/bin/env >&2
      echo done >&2
      """,
      environment: environment
    )
    try await log.waitFor("Host stderr: done")
    #expect(log.text.contains("has token"))
    #expect(log.text.contains("KEPT=yes"))
    let names = log.text.matches(of: /TITAN_\w+/).map { String($0.output) }
    #expect(names == ["TITAN_HOST_TOKEN"])
    #expect(!log.text.contains(testToken.rawValue))
  }

  @Test
  func logsStderrByLineWithSessionID() async throws {
    try await launch(#"printf 'first\n\nsec' >&2; sleep 0.1; printf 'ond\nlast' >&2"#)
    try await log.waitFor("last")
    let lines = log.text.split(separator: "\n").filter { $0.contains("Host stderr") }
    #expect(lines == ["first", "second", "last"].map { #"info Host stderr: \#($0) ["session": s1]"# })
  }

  @Test
  func neverLogsToken() async throws {
    try await launch(#"echo "token: $TITAN_HOST_TOKEN." >&2"#)
    try await log.waitFor("token: <token>.")
    #expect(!log.text.contains(credentials.token.rawValue))
  }

  @Test(arguments: ["yes | head -c 300000 >&2", "head -c 300000 /dev/zero | tr '\\0' x >&2"])
  func drainsMoreThanPipeHolds(output: String) async throws {
    try await launch("\(output); echo; echo done >&2")
    try await log.waitFor("done")
  }

  @Test
  func reportsProgramThatCannotRun() async throws {
    let provisioner: LocalProcessProvisioner
    let path: String
    do {
      let script = try HostScript("")
      path = script.url.path
      provisioner = try self.provisioner(script, environment: [:])
    }
    let error = await #expect(throws: HostLaunchError.self) { try await provisioner.launch(credentials) }
    #expect(error?.localizedDescription.contains(path) == true)
    #expect(error?.localizedDescription.contains(credentials.token.rawValue) == false)
  }

  @Test(arguments: [
    ("exit 0", HostExit.exited(code: 0)),
    ("exit 3", .exited(code: 3)),
    ("kill -KILL $$", .killed(signal: SIGKILL)),
  ])
  func reportsHowHostExited(body: String, exit: HostExit) async throws {
    let host = try await launch(body)
    #expect(await host.waitUntilExit() == exit)
    await host.stop()
    #expect(await host.waitUntilExit() == exit)
  }

  @Test
  func stopsHostWithSIGTERM() async throws {
    let host = try await launch("trap 'exit 7' TERM; echo ready >&2; while :; do sleep 0.01; done")
    try await log.waitFor("ready")
    await host.stop()
    #expect(await host.waitUntilExit() == .exited(code: 7))
  }

  @Test
  func killsHostThatIgnoresSIGTERMAfterThreeSeconds() async throws {
    let host = try await launch(HostScript.ignoringSIGTERM)
    let pid = try #require(host as? LocalHostProcess).pid
    try await log.waitFor("ready")
    let stopping = Task { await host.stop() }
    try await log.waitFor("ignored")

    await clock.advance(by: .milliseconds(2900))
    #expect(!log.text.contains("Killing"))
    #expect(processExists(pid))

    await clock.advance(by: .milliseconds(100))
    await stopping.value
    #expect(await host.waitUntilExit() == .killed(signal: SIGKILL))
    #expect(!processExists(pid))
    #expect(log.text.contains(/warning Killing a host that ignored SIGTERM.*"session": s1/))
  }

  @Test
  func hostThatNeverRegistersFailsStartAndIsKilled() async throws {
    let script = try HostScript(HostScript.ignoringSIGTERM)
    let tokens = InMemoryHostTokenStore()
    let provisioner = RecordingProvisioner(base: try provisioner(script, environment: ["PATH": "/usr/bin:/bin"]))
    let launcher = withDependencies {
      $0.suspendingClock = clock
      $0.uuid = .init { UUID() }
    } operation: {
      let sessions = HostSessionFactory(tokens: tokens, store: TestHostMessageStore(), logger: log.logger)
      return HostSessionLauncher(sessions: sessions, provisioner: provisioner)
    }
    let starting = Task { try await launcher.start() }
    try await log.waitFor("ready")
    let (credentials, host) = try await provisioner.nextLaunch()
    #expect(tokens.session(for: credentials.token) != nil)

    await clock.advance(by: .milliseconds(14_900))
    #expect(!log.text.contains("Session ended"))
    await clock.advance(by: .milliseconds(100))
    let reason = "The host didn't connect within 15 seconds."
    await #expect(throws: AgentSessionError.startFailed(reason: reason)) { try await starting.value }
    #expect(tokens.session(for: credentials.token) == nil)
    let line = try #require(log.text.split(separator: "\n").first { $0.contains("Session ended") })
    #expect(line.contains(reason))
    #expect(line.contains(credentials.sessionID))

    try await log.waitFor("ignored")
    await clock.advance(by: LocalHostProcess.stopLimit)
    #expect(await host.waitUntilExit() == .killed(signal: SIGKILL))
  }

  @discardableResult
  private func launch(_ body: String, environment: [String: String] = ["PATH": "/usr/bin:/bin"]) async throws -> any RunningHost {
    let script = try HostScript(body)
    var logger = log.logger
    logger[metadataKey: "session"] = "\(credentials.sessionID)"
    let host = try await withLogger(logger) { _ in try await provisioner(script, environment: environment).launch(credentials) }
    // The shell opens the script only once it runs, so keep the file until the host is gone.
    Task {
      _ = await host.waitUntilExit()
      withExtendedLifetime(script) {}
    }
    return host
  }

  private func provisioner(_ script: HostScript, environment: [String: String]) throws -> LocalProcessProvisioner {
    let port = ListeningPort()
    port.set(4321)
    return try withDependencies {
      $0.continuousClock = clock
    } operation: {
      LocalProcessProvisioner(
        executable: try HostExecutable(environment: ["TITAN_HOST_EXECUTABLE": script.url.path], daemon: nil),
        environment: environment,
        port: port
      )
    }
  }
}

/// Tells the test about each host that `base` launches.
private final class RecordingProvisioner: HostProvisioning {
  private let base: any HostProvisioning
  private let launches = AsyncStream<(HostCredentials, any RunningHost)>.makeStream()

  init(base: any HostProvisioning) {
    self.base = base
  }

  func launch(_ credentials: HostCredentials) async throws -> any RunningHost {
    let host = try await base.launch(credentials)
    launches.continuation.yield((credentials, host))
    return host
  }

  func nextLaunch() async throws -> (HostCredentials, any RunningHost) {
    for await launch in launches.stream { return launch }
    throw CancellationError()
  }
}
