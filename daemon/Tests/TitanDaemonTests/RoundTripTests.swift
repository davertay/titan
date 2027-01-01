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

/// Uses the compiled Harness Host with its echo driver.
@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.suspendingClock = SuspendingClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct RoundTripTests {
  @Test
  func promptsInOneSessionShareHostProcess() async throws {
    let port = try freePort()
    let environment = testEnvironment(port: port, host: try compiledHost())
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

    let host = String(try #require(hosts.first))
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
    try await withDaemon(environment: environment, logger: log.logger) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let sessionID = try await client.startSession()
      #expect(try await client.sendPrompt("hi", sessionID: sessionID).reduce("", +) == "hi")
    }
  }

  @Test
  func savesEveryEventOfReplyOnce() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = DatabaseFile(url: folder.appending(path: "daemon.sqlite"))
    let environment = ["TITAN_HOST_EXECUTABLE": try compiledHost().path]
    // Long enough for several batches.
    let words = (1...30).map { "word\($0) " }
    let sessionID = try await withDaemon(environment: environment, databaseFile: file, logger: noOpLogger) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let sessionID = try await client.startSession()
      #expect(try await client.sendPrompt(words.joined(), sessionID: sessionID).reduce("", +) == words.joined())
      return sessionID
    }

    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    let (records, sharedEvents) = try await database.writer.read { db in
      (try HostEventRecord.order(by: \.seq).fetchAll(db), try EventRecord.all.fetchAll(db))
    }
    #expect(records.allSatisfy { $0.sessionID == sessionID })
    #expect(records.map(\.seq) == Array(1...words.count + 2))
    let events = try records.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) }
    #expect(events == [.sessionStarted] + words.map { .textDelta(.init(text: $0)) } + [.turnEnd(.init(reason: .completed))])
    #expect(sharedEvents == [])
  }

  @Test
  func droppedConnectionsLoseAndRepeatNothing() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = DatabaseFile(url: folder.appending(path: "daemon.sqlite"))
    let proxy = try DroppingProxy()
    let proxyPort = try await proxy.start()
    let script = try HostScript(#"exec '\#(compiledHost().path)' --daemon ws://127.0.0.1:\#(proxyPort)/host "$3" "$4" "$5" "$6""#)
    let words = (1...100).map { "word\($0) " }
    try await withDaemon(environment: ["TITAN_HOST_EXECUTABLE": script.url.path], databaseFile: file, logger: noOpLogger) { port in
      proxy.forward(to: port)
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let sessionID = try await client.startSession()
      var reply: [String] = []
      for try await text in await client.sendPrompt(words.joined(), sessionID: sessionID) {
        reply.append(text)
        if [10, 30, 70].contains(reply.count) { proxy.dropConnections() }
      }
      #expect(reply == words)
      #expect(proxy.acceptedConnections >= 4)
    }

    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    let records = try await database.writer.read { db in try HostEventRecord.order(by: \.seq).fetchAll(db) }
    #expect(records.map(\.seq) == Array(1...words.count + 2))
    let events = try records.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) }
    #expect(events == [.sessionStarted] + words.map { .textDelta(.init(text: $0)) } + [.turnEnd(.init(reason: .completed))])
  }

  @Test
  func silentConnectionLosesAndRepeatsNothing() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = DatabaseFile(url: folder.appending(path: "daemon.sqlite"))
    let proxy = try DroppingProxy()
    let proxyPort = try await proxy.start()
    let script = try HostScript(#"exec '\#(compiledHost().path)' --daemon ws://127.0.0.1:\#(proxyPort)/host "$3" "$4" "$5" "$6""#)
    let words = (1...100).map { "word\($0) " }
    let log = LogRecorder()
    let clock = TestClock()
    try await withDependencies {
      $0.suspendingClock = clock
    } operation: {
      try await withDaemon(environment: ["TITAN_HOST_EXECUTABLE": script.url.path], databaseFile: file, logger: log.logger) { port in
        proxy.forward(to: port)
        let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
        let sessionID = try await client.startSession()
        var reply: [String] = []
        for try await text in await client.sendPrompt(words.joined(), sessionID: sessionID) {
          reply.append(text)
          guard reply.count == 10 else { continue }
          proxy.silenceConnections()
          // What was already on its way can arrive after an advance, and then the daemon waits for longer.
          while !log.text.contains("Dropping a silent host's connection") {
            await clock.advance(by: HostConnection.silenceLimit)
          }
        }
        #expect(reply == words)
        #expect(proxy.acceptedConnections == 2)
      }
    }

    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    let records = try await database.writer.read { db in try HostEventRecord.order(by: \.seq).fetchAll(db) }
    #expect(records.map(\.seq) == Array(1...words.count + 2))
    let events = try records.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) }
    #expect(events == [.sessionStarted] + words.map { .textDelta(.init(text: $0)) } + [.turnEnd(.init(reason: .completed))])
  }

  @Test
  func promptsAroundDropsRunExactlyOnce() async throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let file = DatabaseFile(url: folder.appending(path: "daemon.sqlite"))
    let proxy = try DroppingProxy()
    let proxyPort = try await proxy.start()
    let script = try HostScript(#"exec '\#(compiledHost().path)' --daemon ws://127.0.0.1:\#(proxyPort)/host "$3" "$4" "$5" "$6""#)
    let prompts = (1...12).map { "prompt\($0)" }
    try await withDaemon(environment: ["TITAN_HOST_EXECUTABLE": script.url.path], databaseFile: file, logger: noOpLogger) { port in
      proxy.forward(to: port)
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let sessionID = try await client.startSession()
      for (index, prompt) in prompts.enumerated() {
        // Drops before, while and after the prompt reaches the host.
        if index % 4 == 0 { proxy.dropConnections() }
        async let reply = client.sendPrompt(prompt, sessionID: sessionID).reduce("", +)
        try await Task.sleep(for: .milliseconds(index % 4))
        proxy.dropConnections()
        #expect(try await reply == prompt)
      }
    }

    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    let (records, unfinished) = try await database.writer.read { db in
      (try HostEventRecord.order(by: \.seq).fetchAll(db), try HostCommandRecord.all.fetchAll(db))
    }
    let events = try records.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) }
    #expect(events == [.sessionStarted] + prompts.flatMap { [.textDelta(.init(text: $0)), .turnEnd(.init(reason: .completed))] })
    #expect(Set(records.map(\.commandID)).count == prompts.count + 1)
    #expect(unfinished == [])
  }

  @Test
  func killingHostFailsOnlyItsOwnSession() async throws {
    let log = LogRecorder()
    let environment = ["TITAN_HOST_EXECUTABLE": try compiledHost().path]
    try await withDaemon(environment: environment, logger: log.logger) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let doomed = try await client.startSession()
      let pid = try #require(log.text.firstMatch(of: /"pid": (\d+)/).flatMap { Int32($0.1) })
      let other = try await client.startSession()
      let otherPrompt = String(repeating: "word ", count: 50)
      async let otherReply = client.sendPrompt(otherPrompt, sessionID: other).reduce("", +)

      let code = await failure(of: client.sendPrompt(endlessPrompt, sessionID: doomed)) { kill(pid, SIGKILL) }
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
    let environment = testEnvironment(port: port, host: script.url)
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
    try await withDaemon(environment: environment, logger: log.logger) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      let error = await #expect(throws: DaemonClientError.self) { try await client.startSession() }
      #expect(error?.localizedDescription.contains("The host exited with code 2.") == true)
      try await log.waitFor(#"unknown driver "missing""#)
    }
    let line = try #require(log.text.split(separator: "\n").first { $0.contains("unknown driver") })
    #expect(line.contains(/"session": [0-9A-F-]{36}/))
  }

  @Test
  func hostThatCannotConnectLeavesReasonInDaemonLog() async throws {
    // Port 1 is reserved, so nothing listens on it.
    let script = try HostScript(#"exec '\#(compiledHost().path)' --daemon ws://127.0.0.1:1/host "$3" "$4" "$5" "$6""#)
    let log = LogRecorder()
    let clock = TestClock()
    let environment = ["TITAN_HOST_EXECUTABLE": script.url.path]
    try await withDependencies {
      $0.suspendingClock = clock
    } operation: {
      try await withDaemon(environment: environment, logger: log.logger) { port in
        let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
        let starting = Task { try await client.startSession() }
        try await log.waitFor("can't reach the daemon")
        await clock.advance(by: HostSession.startLimit)
        await #expect(throws: DaemonClientError.self) { try await starting.value }
      }
    }
    #expect(log.text.contains(/Host stderr: .*can't reach the daemon.*"session": [0-9A-F-]{36}/))
    #expect(log.text.contains("The host didn't connect within 15 seconds."))
  }

  @Test
  func diagnosticFromHostIsRecordedAsIssue() async throws {
    let script = try faultyHost()
    let log = LogRecorder()
    let environment = ["TITAN_HOST_EXECUTABLE": script.url.path]
    try await withKnownIssue {
      try await withDaemon(environment: environment, logger: log.logger) { port in
        let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
        let sessionID = try await client.startSession()
        #expect(try await client.sendPrompt("hi", sessionID: sessionID).reduce("", +) == "")
      }
    } matching: { issue in
      issue.comments.contains { $0.rawValue.contains(/Host diagnostic at src\/faulty-driver\.ts:\d+: the faulty driver got a prompt/) }
    }
  }

  @Test
  func diagnosticFromHostReachesTitandLogWithSessionID() async throws {
    let script = try faultyHost()
    let port = try freePort()
    let titand = try await startTitand(port: port, environment: testEnvironment(port: port, host: script.url))

    let titanctl = try Executable("titanctl", ["prompt", "hi"], environment: testEnvironment(port: port))
    #expect(await titanctl.exitStatus() == 0)
    let sessionID = try #require(titanctl.output().stderr.wholeMatch(of: /Session: (\S+)\n/)?.1)

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    let lines = titand.output().stderr.split(separator: "\n")
    let problem = /src\/faulty-driver\.ts:\d+: the faulty driver got a prompt/
    let entry = try #require(lines.first { $0.contains("Host diagnostic at ") && $0.contains("session=") })
    #expect(entry.contains(problem))
    #expect(entry.contains(" error "))
    #expect(entry.contains(sessionID))
    #expect(lines.contains { $0.contains("Host stderr: ") && $0.contains(problem) })
  }

  @Test(arguments: [("throw", "TypeError"), ("reject", "RangeError")])
  func crashedHostFailsPromptAndLeavesDiagnosticInTitandLog(word: String, type: String) async throws {
    let script = try faultyHost()
    let port = try freePort()
    let titand = try await startTitand(port: port, environment: testEnvironment(port: port, host: script.url))

    let titanctl = try Executable("titanctl", ["prompt", "\(word) private-content"], environment: testEnvironment(port: port))
    #expect(await titanctl.exitStatus() == 1)
    let output = titanctl.output()
    #expect(output.stdout.isEmpty)
    #expect(output.stderr.contains("(turnFailed)"))
    #expect(!output.all.contains("private-content"))
    let sessionID = try #require(output.stderr.firstMatch(of: /Session: (\S+)\n/)?.1)

    titand.signal(SIGTERM)
    #expect(await titand.exitStatus() == 0)
    let log = titand.output().all
    let diagnostic = try Regex(#"Host diagnostic at src/faulty-driver\.ts:\d+: Uncaught \#(type)"#)
    let entry = try #require(log.split(separator: "\n").first { $0.contains(diagnostic) })
    #expect(entry.contains(" error "))
    #expect(entry.contains("session=\(sessionID)"))
    #expect(log.contains("The host exited with code 1."))
    #expect(!log.contains("private-content"))
  }

  /// The real host, with a driver that causes problems on request.
  private func faultyHost() throws -> HostScript {
    try HostScript(#"exec '\#(compiledHost().path)' "$1" "$2" "$3" "$4" --driver faulty"#)
  }

  /// Returns the code of the error that ends the reply, or `nil` if it ends in another way.
  private func failure(of reply: some AsyncSequence<String, any Error>, onText: () -> Void = {}) async -> ClientProtocol.ErrorCode? {
    do {
      for try await _ in reply { onText() }
    } catch DaemonClientError.refused(let code, _) {
      return code
    } catch {}
    return nil
  }
}
