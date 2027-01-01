import ClientProtocol
import DaemonClient
import Dependencies
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

/// Checks that no host process outlives a daemon that was asked to stop.
@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.suspendingClock = SuspendingClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct ShutdownTests {
  @Test(arguments: [SIGINT, SIGTERM])
  func signalFailsTurnAndStopsEveryHost(signal: Int32) async throws {
    let (titand, client, sessionIDs) = try await startTitandWithSessions()
    let hosts = try childProcesses(of: titand.pid)
    #expect(hosts.count == sessionIDs.count)

    var reply = await client.sendPrompt(endlessPrompt, sessionID: sessionIDs[0]).makeAsyncIterator()
    #expect(try await reply.next() == "a ")
    titand.signal(signal)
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
