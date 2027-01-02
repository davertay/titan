import ClientProtocol
import DaemonClient
import Dependencies
import DependenciesTestSupport
import Foundation
import HostProtocol
import SQLiteData
import Testing

@testable import DaemonStore
@testable import TitanDaemon

/// Starts a daemon on the database that an earlier one left behind.
@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.suspendingClock = SuspendingClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
final class RestartTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private var file: DatabaseFile { DatabaseFile(url: folder.appending(path: "daemon.sqlite")) }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test(arguments: [SIGKILL, SIGTERM])
  func hostFinishesTurnAfterDaemonRestarts(signal: Int32) async throws {
    let port = try freePort()
    let environment = environment(port: port, host: try compiledHost())
    let stopped = try await startTitand(port: port, environment: environment)
    let words = (1...100).map { "word\($0) " }
    let firstClient = try await connect(to: port)
    let sessionID = try await firstClient.startSession()
    let host = try #require(try childProcesses(of: stopped.pid).first)
    defer { if processExists(host) { kill(host, SIGKILL) } }
    let hostToken = try #require(try run("/bin/ps", "-E", "-ww", "-o", "command=", "-p", "\(host)").firstMatch(of: /TITAN_HOST_TOKEN=(\S+)/)?.1)
    var reply = await firstClient.sendPrompt(words.joined(), sessionID: sessionID).makeAsyncIterator()
    for word in words.prefix(10) { #expect(try await reply.next() == word) }
    stopped.signal(signal)
    #expect(await stopped.exitStatus() == (signal == SIGKILL ? -SIGKILL : 0))

    let titand = try await startTitand(port: port, environment: environment)
    let client = try await connect(to: port)
    #expect(await refusal { try await client.sendPrompt("too soon", sessionID: sessionID).reduce("", +) } == .busySession)
    var answer: String?
    while answer == nil {
      do {
        answer = try await client.sendPrompt("again", sessionID: sessionID).reduce("", +)
      } catch DaemonClientError.refused(code: .busySession, _) {
        try await Task.sleep(for: .milliseconds(20))
      }
    }
    #expect(answer == "again")
    #expect(processExists(host))
    #expect(try childProcesses(of: titand.pid) == [])

    // The database's other files hold what SQLite hasn't moved into the main one yet.
    let contents = try FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil).map { try Data(contentsOf: $0) }
    #expect(contents.contains { $0.range(of: Data(sessionID.utf8)) != nil })
    #expect(contents.allSatisfy { $0.range(of: Data(hostToken.utf8)) == nil })

    titand.signal(SIGINT)
    #expect(await titand.exitStatus() == 0)
    while processExists(host) { try await Task.sleep(for: .milliseconds(5)) }
    let log = stopped.output().all + titand.output().all
    #expect(log.contains("Host reconnected"))
    #expect(!log.contains(hostToken))

    let saved = try savedRecords()
    #expect(saved.sessions == [])
    #expect(saved.commands == [])
    #expect(saved.events.allSatisfy { $0.sessionID == sessionID })
    #expect(saved.events.map(\.seq) == Array(1...words.count + 4))
    let events = try saved.events.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) }
    let end = HostEvent.turnEnd(.init(reason: .completed))
    #expect(events == [.sessionStarted] + words.map { .textDelta(.init(text: $0)) } + [end, .textDelta(.init(text: "again")), end])
  }

  @Test
  func hostThatWasAwayDuringInterruptIsRefusedLater() async throws {
    let port = try freePort()
    let environment = environment(port: port, host: try compiledHost())
    let killed = try await startTitand(port: port, environment: environment)
    _ = try await connect(to: port).startSession()
    let host = try #require(try childProcesses(of: killed.pid).first)
    defer { if processExists(host) { kill(host, SIGKILL) } }
    killed.signal(SIGKILL)
    #expect(await killed.exitStatus() == -SIGKILL)
    // A paused host can't redial. Pausing it any earlier would let its parent's exit kill it.
    kill(host, SIGSTOP)

    let interrupted = try await startTitand(port: port, environment: environment)
    interrupted.signal(SIGINT)
    #expect(await interrupted.exitStatus() == 0)
    #expect(interrupted.output().all.contains("Waiting for the host of a restored session"))
    #expect(processExists(host))
    #expect(try savedRecords().sessions == [])

    let titand = try await startTitand(port: port, environment: environment)
    kill(host, SIGCONT)
    while processExists(host) { try await Task.sleep(for: .milliseconds(5)) }
    titand.signal(SIGINT)
    #expect(await titand.exitStatus() == 0)
    #expect(!titand.output().all.contains("restored session"))
  }

  @Test
  func hostOfSessionThatWasStillStartingIsRefusedAndExits() async throws {
    let restarted = folder.appending(path: "restarted")
    // The daemon is killed while it waits for the host to connect.
    let script = try HostScript(#"until [ -e '\#(restarted.path)' ]; do sleep 0.01; done; exec '\#(compiledHost().path)' "$@""#)
    let port = try freePort()
    let environment = environment(port: port, host: script.url).merging(["PATH": "/usr/bin:/bin"]) { given, _ in given }
    let killed = try await startTitand(port: port, environment: environment)
    let firstClient = try await connect(to: port)
    let starting = Task { try await firstClient.startSession() }
    var host: Int32?
    while host == nil {
      try await Task.sleep(for: .milliseconds(5))
      host = try childProcesses(of: killed.pid).first
    }
    let pid = try #require(host)
    defer { if processExists(pid) { kill(pid, SIGKILL) } }
    killed.signal(SIGKILL)
    #expect(await killed.exitStatus() == -SIGKILL)
    await #expect(throws: DaemonClientError.self) { try await starting.value }

    let titand = try await startTitand(port: port, environment: environment)
    #expect(processExists(pid))
    try Data().write(to: restarted)
    while processExists(pid) { try await Task.sleep(for: .milliseconds(5)) }
    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    #expect(!titand.output().all.contains("restored session"))
  }

  @Test
  func failedStartOfDaemonKeepsSavedSessions() async throws {
    try await saveSession()
    let port = try freePort()
    let other = try await startTitand(port: port)
    let titand = try Executable("titand", environment: environment(port: port))
    #expect(await titand.exitStatus() != 0)
    #expect(titand.output().stderr.contains("Port \(port) is already in use"))
    #expect(other.isRunning)
    let saved = try savedRecords()
    #expect(saved.sessions.map(\.sessionID) == ["s1"])
    #expect(saved.commands.map(\.commandID) == ["c2"])
  }

  @Test
  func hostThatReturnsGetsItsUnfinishedPrompt() async throws {
    try await saveSession()
    let clock = TestClock()
    try await withRestartedDaemon(clock: clock) { port, client, _ in
      await clock.advance(by: .seconds(299))
      #expect(await refusal { try await client.sendPrompt("too soon", sessionID: "s1").reduce("", +) } == .busySession)
      let host = TestHost(port: port, token: testHostToken, lastSeq: 2)
      try await host.register(sessionID: "s1")
      #expect(try await host.nextResume() == 2)
      let (text, command) = try await host.nextPrompt()
      #expect(text == "hi")
      #expect(command.id == "c2")
      // Long enough for the limit to pass if the host's return didn't stop it.
      try await host.exchangeHeartbeats(21, on: clock)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)

      async let reply = client.sendPrompt("again", sessionID: "s1").reduce("", +)
      let (nextText, next) = try await host.nextPrompt()
      #expect(nextText == "again")
      try await host.send(.textDelta(.init(text: "hello")), answering: next)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: next)
      #expect(try await reply == "hello")
    }
  }

  @Test
  func sessionEndsIfHostDoesNotReturnWithinFiveMinutes() async throws {
    try await saveSession()
    let clock = TestClock()
    try await withRestartedDaemon(clock: clock) { port, client, log in
      await clock.advance(by: .seconds(299))
      #expect(await refusal { try await client.sendPrompt("hi", sessionID: "s1").reduce("", +) } == .busySession)
      #expect(await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(testHostToken.rawValue)") == 101)

      await clock.advance(by: .seconds(1))
      try await log.waitFor("The host didn't return within 5 minutes of the daemon's restart.")
      #expect(await refusal { try await client.sendPrompt("hi", sessionID: "s1").reduce("", +) } == .unknownSession)
      #expect(await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(testHostToken.rawValue)") == 401)
    }
    let saved = try savedRecords()
    #expect(saved.sessions == [])
    #expect(saved.commands == [])
  }

  /// Leaves behind a session "s1" whose host was answering the prompt "hi" when its daemon crashed.
  private func saveSession() async throws {
    let database = try DaemonDatabase(file: file)
    let store = HostMessageStore(database: database)
    try await store.saveSession(id: "s1", tokenHash: testHostToken.hash)
    try await store.save(.init(id: "c2", command: .sendPrompt(.init(text: "hi"))), sessionID: "s1")
    let events = [
      HostMessage.Event(seq: 1, commandId: "c1", event: .sessionStarted),
      HostMessage.Event(seq: 2, commandId: "c2", event: .textDelta(.init(text: "hi"))),
    ]
    try await store.save(events, sessionID: "s1")
    try database.close()
  }

  /// The daemon has no host to launch, which must not stop it from restoring sessions.
  private func withRestartedDaemon(clock: TestClock<Duration>, _ body: (Int, DaemonClient, LogRecorder) async throws -> Void) async throws {
    let log = LogRecorder()
    try await withDependencies {
      $0.suspendingClock = clock
    } operation: {
      try await withDaemon(environment: [:], databaseFile: file, logger: log.logger) { port in
        try await body(port, try await connect(to: port), log)
      }
    }
    #expect(!log.text.contains(testHostToken.rawValue))
  }

  private func environment(port: Int, host: URL? = nil) -> [String: String] {
    testEnvironment(port: port, host: host).merging(["TITAN_DATABASE": file.path]) { given, _ in given }
  }

  private func connect(to port: Int) async throws -> DaemonClient {
    try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
  }

  /// What the database holds once no daemon is using it.
  private func savedRecords() throws -> (sessions: [HostSessionRecord], commands: [HostCommandRecord], events: [HostEventRecord]) {
    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    return try database.writer.read { db in
      (try HostSessionRecord.all.fetchAll(db), try HostCommandRecord.all.fetchAll(db), try HostEventRecord.order(by: \.seq).fetchAll(db))
    }
  }

  /// Returns the code the daemon refused the request with, or `nil` if it didn't.
  private func refusal(_ request: () async throws -> String) async -> ClientProtocol.ErrorCode? {
    do {
      _ = try await request()
    } catch DaemonClientError.refused(let code, _) {
      return code
    } catch {}
    return nil
  }
}
