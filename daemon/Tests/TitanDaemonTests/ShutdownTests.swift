import ClientProtocol
import DaemonClient
import Dependencies
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

/// SIGINT stops every host, and SIGTERM leaves them to the next daemon. `RestartTests` has what that daemon does.
@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.suspendingClock = SuspendingClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct ShutdownTests {
  @Test
  func interruptFailsTurnAndStopsEveryHost() async throws {
    let (titand, client, sessionIDs) = try await startTitandWithSessions()
    let hosts = try childProcesses(of: titand.pid)
    #expect(hosts.count == sessionIDs.count)

    var reply = await client.sendPrompt(endlessPrompt, sessionID: sessionIDs[0]).makeAsyncIterator()
    #expect(try await reply.next() == "a ")
    titand.signal(SIGINT)
    let error = await #expect(throws: DaemonClientError.self) {
      while try await reply.next() != nil {}
    }
    let ended = AgentSessionError.ended(reason: RunningSessions.shutdownReason)
    #expect(error == .refused(code: .turnFailed, message: ended.localizedDescription))

    #expect(await titand.exitStatus() == 0)
    #expect(hosts.filter(processExists) == [])
    let log = titand.output().stderr.split(separator: "\n")
    #expect(log.filter { $0.contains(" warning ") } == [])
    for id in sessionIDs {
      #expect(log.contains { $0.contains("Session ended") && $0.contains("session=\(id)") })
    }
  }

  @Test
  func terminationLeavesEveryHostRunning() async throws {
    let (titand, client, sessionIDs) = try await startTitandWithSessions()
    let hosts = try childProcesses(of: titand.pid)
    defer { hosts.filter(processExists).forEach { kill($0, SIGKILL) } }
    #expect(hosts.count == sessionIDs.count)

    var reply = await client.sendPrompt(endlessPrompt, sessionID: sessionIDs[0]).makeAsyncIterator()
    #expect(try await reply.next() == "a ")
    titand.signal(SIGTERM)
    let error = await #expect(throws: DaemonClientError.self) {
      while try await reply.next() != nil {}
    }
    #expect(error == .refused(code: .daemonRestarting, message: AgentSessionError.daemonRestarting.localizedDescription))

    #expect(await titand.exitStatus() == 0)
    // Long enough for a host that was told to stop to exit.
    try await Task.sleep(for: .seconds(1))
    #expect(hosts.allSatisfy(processExists))
    #expect(!titand.output().stderr.contains("Session ended"))
  }

  @Test
  func terminationEndsSessionThatIsStillStarting() async throws {
    let script = try HostScript("exec sleep 60")
    let port = try freePort()
    let environment = testEnvironment(port: port, host: script.url).merging(["PATH": "/usr/bin:/bin"]) { given, _ in given }
    let titand = try await startTitand(port: port, environment: environment)
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    let starting = Task { try await client.startSession() }
    var hosts: [Int32] = []
    while hosts.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
      hosts = try childProcesses(of: titand.pid)
    }
    defer { hosts.filter(processExists).forEach { kill($0, SIGKILL) } }

    titand.signal(SIGTERM)
    await expectShutdownFailure { try await starting.value }
    #expect(await titand.exitStatus() == 0)
    #expect(hosts.filter(processExists) == [])
  }

  @Test(arguments: [(false, 1000), (true, 1001)])
  func closeCodeTellsHostWhetherToReturn(isRestart: Bool, code: Int) async throws {
    let (launcher, provisioner, tokens) = launcherOfTestHosts()
    let closure = try await withDaemon(hostTokens: tokens, launcher: launcher, isRestart: isRestart) { port in
      let (_, host) = try await startSession(port: port, provisioner: provisioner)
      return Task { try await host.closure().code }
    }
    #expect(try await closure.value == code)
    #expect(provisioner.allProcesses.map(\.isRunning) == [isRestart])
  }

  /// A normal close would make the host exit.
  @Test
  func restartNeverClosesUnregisteredHostNormally() async throws {
    let (launcher, provisioner, tokens) = launcherOfTestHosts()
    let (peer, refusal) = try await withDaemon(hostTokens: tokens, launcher: launcher, isRestart: true) { port in
      let (credentials, _) = try await startSession(port: port, provisioner: provisioner)
      let peer = try await silentWebSocket(path: "/host", port: port, token: credentials.token.rawValue)
      // The silent connection holds up the shutdown for long enough to see how the daemon treats a host that redials.
      let refusal = Task {
        while true {
          let status = await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(credentials.token.rawValue)")
          if status != 101 { return status }
        }
      }
      return (peer, refusal)
    }
    defer { close(peer) }
    #expect(await refusal.value == 503)
    do {
      #expect(try await receive(from: peer, maxBytes: 1024).isEmpty)
    } catch let error as POSIXError where error.code == .ECONNRESET {}
  }

  @Test
  func hostsOutliveKilledDaemonUntilSignalled() async throws {
    let (titand, client, sessionIDs) = try await startTitandWithSessions()
    let hosts = try childProcesses(of: titand.pid)
    defer { hosts.filter(processExists).forEach { kill($0, SIGKILL) } }
    #expect(hosts.count == sessionIDs.count)
    var reply = await client.sendPrompt(endlessPrompt, sessionID: sessionIDs[0]).makeAsyncIterator()
    #expect(try await reply.next() == "a ")

    titand.signal(SIGKILL)
    #expect(await titand.exitStatus() == -SIGKILL)
    // Long enough for a host that doesn't redial to exit.
    try await Task.sleep(for: .seconds(1))
    #expect(hosts.allSatisfy(processExists))

    hosts.forEach { kill($0, SIGTERM) }
    while hosts.contains(where: processExists) {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  @Test
  func shutdownFailsLaunchesAndKillsTheirHostsTogether() async throws {
    let clock = TestClock()
    let log = LogRecorder()
    let shuttingDown = try await withStubbornHosts(clock: clock, log: log) { client in
      let starts = (1...3).map { _ in Task { try await client.startSession() } }
      try await log.waitFor("Host stderr: ready", lines: starts.count)
      return Task {
        for start in starts { await expectShutdownFailure { try await start.value } }
        await expectShutdownFailure { try await client.startSession() }
        try await log.waitFor("Host stderr: ignored", lines: starts.count)
        // The clock moves only once, so hosts stopped one after another would never all be killed.
        await clock.advance(by: LocalHostProcess.stopLimit)
      }
    }
    try await shuttingDown.value
    let killings = log.text.matches(of: /Killing a host.*"session": ([0-9A-F-]{36})/).map(\.1)
    #expect(Set(killings).count == 3)
    let hosts = launchedHosts(in: log)
    #expect(hosts.count == 3)
    #expect(hosts.filter(processExists) == [])
  }

  @Test
  func shutdownWaitsForHostOfEarlierFailedStart() async throws {
    let clock = TestClock()
    let log = LogRecorder()
    let shuttingDown = try await withStubbornHosts(clock: clock, log: log) { client in
      let start = Task { try await client.startSession() }
      try await log.waitFor("Host stderr: ready")
      await clock.advance(by: HostSession.startLimit)
      await #expect(throws: DaemonClientError.self) { try await start.value }
      try await log.waitFor("Host stderr: ignored")
      return Task {
        // Long enough for a daemon that doesn't wait to stop first.
        try await Task.sleep(for: .milliseconds(500))
        await clock.advance(by: LocalHostProcess.stopLimit)
      }
    }
    let hosts = launchedHosts(in: log)
    #expect(hosts.count == 1)
    #expect(hosts.filter(processExists) == [])
    try await shuttingDown.value
  }

  private func startTitandWithSessions() async throws -> (Executable, DaemonClient, [String]) {
    let port = try freePort()
    let environment = testEnvironment(port: port, host: try compiledHost())
    let titand = try await startTitand(port: port, environment: environment)
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    var sessionIDs: [String] = []
    for _ in 1...3 { sessionIDs.append(try await client.startSession()) }
    return (titand, client, sessionIDs)
  }

  private func launcherOfTestHosts() -> (HostSessionLauncher, TestHostProvisioner, InMemoryHostTokenStore) {
    let tokens = InMemoryHostTokenStore()
    let provisioner = TestHostProvisioner()
    let sessions = HostSessionFactory(tokens: tokens, store: TestHostMessageStore(), logger: noOpLogger)
    return (HostSessionLauncher(sessions: sessions, provisioner: provisioner), provisioner, tokens)
  }

  private func startSession(port: Int, provisioner: TestHostProvisioner) async throws -> (HostCredentials, TestHost) {
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    async let sessionID = client.startSession()
    let credentials = try await provisioner.nextLaunch()
    let host = TestHost(port: port, token: credentials.token)
    try await host.start(sessionID: credentials.sessionID)
    #expect(try await sessionID == credentials.sessionID)
    return (credentials, host)
  }

  /// Runs a daemon whose hosts never register and ignore SIGTERM, then shuts it down after `body`.
  private func withStubbornHosts<Result: Sendable>(
    clock: TestClock<Duration>,
    log: LogRecorder,
    _ body: (DaemonClient) async throws -> Result
  ) async throws -> Result {
    let script = try HostScript(HostScript.ignoringSIGTERM)
    let environment = ["TITAN_HOST_EXECUTABLE": script.url.path, "PATH": "/usr/bin:/bin"]
    return try await withDependencies {
      $0.continuousClock = clock
      $0.suspendingClock = clock
    } operation: {
      try await withDaemon(environment: environment, logger: log.logger) { port in
        try await body(try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken)))
      }
    }
  }

  private func expectShutdownFailure(_ start: () async throws -> String) async {
    let failure = AgentSessionError.startFailed(reason: RunningSessions.shutdownReason)
    await #expect(throws: DaemonClientError.refused(code: .launchFailed, message: failure.localizedDescription)) { try await start() }
  }

  private func launchedHosts(in log: LogRecorder) -> [Int32] {
    log.text.matches(of: /Launched a host.*"pid": (\d+)/).compactMap { Int32($0.1) }
  }
}
