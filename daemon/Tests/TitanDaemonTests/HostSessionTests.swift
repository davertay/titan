import ClientProtocol
import DaemonClient
import Dependencies
import DependenciesTestSupport
import Foundation
import HostProtocol
import IssueReporting
import Synchronization
import Testing

@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.suspendingClock = SuspendingClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct HostSessionTests {
  @Test
  func streamsRepliesToPromptsOnOneConnection() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      for prompt in ["first", "second"] {
        let events = try await session.send(prompt)
        let (text, command) = try await host.nextPrompt()
        #expect(text == prompt)
        try await host.send(.textDelta(.init(text: "\(prompt) ")), answering: command)
        try await host.send(.textDelta(.init(text: "reply")), answering: command)
        try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
        #expect(try await Self.collect(events) == [.text("\(prompt) "), .text("reply")])
      }
    }
  }

  @Test
  func clientGetsReplyFromHost() async throws {
    try await withHosts { hosts in
      let client = try await DaemonClient(settings: ConnectionSettings(port: hosts.port, token: testToken))
      async let starting = client.startSession()
      let credentials = try await hosts.provisioner.nextLaunch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.start(sessionID: credentials.sessionID)

      let id = try await starting
      async let reply = client.sendPrompt("hi", sessionID: id).reduce("", +)
      let (text, command) = try await host.nextPrompt()
      try await host.send(.textDelta(.init(text: text)), answering: command)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await reply == "hi")
    }
  }

  @Test
  func refusesPromptDuringTurn() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("first")
      await #expect(throws: AgentSessionError.busy) { try await session.send("second") }
      let (_, command) = try await host.nextPrompt()
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [])
    }
  }

  @Test
  func hostErrorFailsStart() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID)
      try await host.send(.error(.init(code: .driverFailed, message: "No ink")), answering: try await host.nextCommand())
      await #expect(throws: AgentSessionError.startFailed(reason: "No ink")) { try await starting.value }
      #expect(try await host.closure().code == 1000)
      #expect(await hosts.accepts(credentials.token) == false)
    }
  }

  @Test
  func sessionAcceptsPromptAfterHostErrorFailsTurn() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let failing = try await session.send("first")
      let (_, first) = try await host.nextPrompt()
      try await host.send(.error(.init(code: .driverFailed, message: "No ink")), answering: first)
      await #expect(throws: AgentSessionError.turnFailed(reason: "No ink")) { try await Self.collect(failing) }

      let events = try await session.send("second")
      let (_, second) = try await host.nextPrompt()
      try await host.send(.textDelta(.init(text: "late")), answering: first)
      try await host.send(.textDelta(.init(text: "fine")), answering: second)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: second)
      #expect(try await Self.collect(events) == [.text("fine")])
    }
  }

  @Test
  func toleratesUnknownMessagesAndEvents() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      try await host.send(.unknown(["type": "later"]))
      try await host.send(.unknown(["type": "later"]), answering: command)
      try await host.send(.textDelta(.init(text: "hi")), answering: command)
      try await host.send(.turnEnd(.init(reason: .unknown("later"))), answering: command)
      #expect(try await Self.collect(events) == [.text("hi")])
    }
  }

  @Test(
    arguments: [
      .string("not json"),
      .string(#"{"type":"register","protocolVersion":1}"#),
      .string(#"{"type":"later"}"#),
      .string(#"{"type":"event","seq":1,"commandId":"c1","event":{"type":"sessionStarted"}}"#),
      .data(Data(#"{"type":"register","protocolVersion":1,"sessionId":"s1"}"#.utf8)),
    ] as [URLSessionWebSocketTask.Message]
  )
  func refusesConnectionThatDoesNotRegisterFirst(message: URLSessionWebSocketTask.Message) async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.send(message)
      let refusal = HostRefusal.notRegistered
      #expect(try await host.closure() == .init(code: 1007, reason: refusal.reason))
      #expect(hosts.log.warnings.contains { $0.contains(refusal.reason) && $0.contains(credentials.sessionID) })
      starting.cancel()
    }
  }

  @Test
  func refusesWrongSessionID() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      // A confused host could send its token here, so what it sent mustn't be logged.
      try await host.register(sessionID: credentials.token.rawValue)
      let refusal = HostRefusal.wrongSession
      #expect(try await host.closure() == .init(code: 1008, reason: refusal.reason))
      #expect(hosts.log.text.contains(refusal.reason))
      starting.cancel()
    }
  }

  @Test
  func tokenWorksOnlyForItsOwnSession() async throws {
    try await withHosts { hosts in
      let (firstStart, first) = try await hosts.launch()
      let (secondStart, second) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: first.token)
      try await host.register(sessionID: second.sessionID)
      #expect(try await host.closure().code == 1008)
      firstStart.cancel()
      secondStart.cancel()
    }
  }

  @Test
  func refusesUnsupportedVersionWithoutDisturbingFirstConnection() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()

      let second = TestHost(port: hosts.port, token: try #require(hosts.token(for: session)))
      try await second.register(sessionID: session.id, protocolVersion: 99)
      let refusal = HostRefusal.unsupportedVersion(99)
      #expect(try await second.closure() == .init(code: 4001, reason: refusal.reason))
      #expect(hosts.log.text.contains(refusal.reason))

      try await host.send(.textDelta(.init(text: "still here")), answering: command)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [.text("still here")])
    }
  }

  @Test
  func unsupportedVersionFailsStart() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID, protocolVersion: 2)
      let reason = "Host protocol version 2 is unsupported. This daemon supports version 1."
      #expect(try await host.closure() == .init(code: HostProtocolConstants.unsupportedVersionCloseCode, reason: reason))
      let error = await #expect(throws: AgentSessionError.self) { try await starting.value }
      #expect(error?.localizedDescription == "The session couldn't start (see the daemon's log): \(reason)")
      #expect(hosts.log.text.contains(reason))
      #expect(await hosts.accepts(credentials.token) == false)
    }
  }

  @Test
  func refusalReasonsFitInWebSocketClose() {
    let refusals: [HostRefusal] = [.notRegistered, .wrongSession, .sessionEnded, .unsupportedVersion(.min)]
    for refusal in refusals {
      #expect(refusal.reason.utf8.count <= 123)
    }
  }

  @Test
  func turnCarriesOnWhenHostReconnects() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      try await host.send(.textDelta(.init(text: "one ")), answering: command)
      host.close()
      try await hosts.waitForNoConnections()
      await #expect(throws: AgentSessionError.busy) { try await session.send("again") }

      let reconnected = try hosts.reconnect(to: session, after: host)
      try await reconnected.register(sessionID: session.id)
      #expect(try await reconnected.nextResume() <= 2)
      try await reconnected.send(.textDelta(.init(text: "two")), answering: command)
      try await reconnected.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [.text("one "), .text("two")])

      _ = try await session.send("again")
      #expect(try await reconnected.nextPrompt().text == "again")
      #expect(hosts.log.warnings.count == 1)
      #expect(hosts.log.warnings.first?.contains("Lost a host's connection") == true)
    }
  }

  @Test
  func startCarriesOnWhenHostReconnects() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID)
      let start = try await host.nextCommand()
      host.close()
      try await hosts.waitForNoConnections()

      let reconnected = TestHost(port: hosts.port, token: credentials.token, after: host)
      try await reconnected.register(sessionID: credentials.sessionID)
      try await reconnected.send(.sessionStarted, answering: start)
      let session = try await starting.value
      _ = try await session.send("hi")
      #expect(try await reconnected.nextPrompt().text == "hi")
    }
  }

  @Test
  func startCommandLostInDropIsSentAgain() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID)
      _ = try await host.nextResume()
      host.close()
      try await hosts.waitForNoConnections()

      try await TestHost(port: hosts.port, token: credentials.token, after: host).start(sessionID: credentials.sessionID)
      _ = try await starting.value
    }
  }

  @Test
  func promptLostInDropIsSentAgain() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("hi")
      host.close()
      try await hosts.waitForNoConnections()

      let reconnected = try hosts.reconnect(to: session, after: host)
      try await reconnected.register(sessionID: session.id)
      let (text, command) = try await reconnected.nextPrompt()
      #expect(text == "hi")
      try await reconnected.send(.textDelta(.init(text: "hello")), answering: command)
      try await reconnected.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [.text("hello")])
    }
  }

  @Test
  func promptWhileIdleHostIsAwayRunsOnReconnect() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      host.close()
      try await hosts.waitForNoConnections()
      let events = try await session.send("hi")
      await #expect(throws: AgentSessionError.busy) { try await session.send("again") }

      let reconnected = try hosts.reconnect(to: session, after: host)
      try await reconnected.register(sessionID: session.id)
      let (text, command) = try await reconnected.nextPrompt()
      #expect(text == "hi")
      try await reconnected.send(.textDelta(.init(text: "hello")), answering: command)
      try await reconnected.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [.text("hello")])
    }
  }

  @Test
  func promptWhileHostIsAwayFailsIfItNeverReturns() async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (session, host) = try await hosts.startSession()
      let credentials = try #require(hosts.provisioner.allCredentials.first)
      host.close()
      try await hosts.waitForNoConnections()
      await clock.advance(by: .seconds(299))
      let events = try await session.send("hi")
      await clock.advance(by: .seconds(1))
      let reason = "The host lost its connection and didn't reconnect within 5 minutes."
      await #expect(throws: AgentSessionError.ended(reason: reason)) { try await Self.collect(events) }
      try await hosts.expectCleanEnd(credentials, reason: reason)
    }
  }

  @Test
  func sessionEndsFiveMinutesAfterLosingHost() async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (session, host) = try await hosts.startSession()
      let credentials = try #require(hosts.provisioner.allCredentials.first)
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      try await host.send(.textDelta(.init(text: "partial")), answering: command)
      host.close()
      try await hosts.waitForNoConnections()
      await clock.advance(by: .seconds(299))
      #expect(!hosts.log.text.contains("Session ended"))
      #expect(await hosts.accepts(credentials.token))

      await clock.advance(by: .seconds(1))
      let reason = "The host lost its connection and didn't reconnect within 5 minutes."
      await #expect(throws: AgentSessionError.ended(reason: reason)) { try await Self.collect(events) }
      await session.waitUntilEnded()
      await #expect(throws: AgentSessionError.ended(reason: reason)) { try await session.send("again") }
      try await hosts.expectCleanEnd(credentials, reason: reason)
    }
  }

  @Test
  func reconnectResetsLimit() async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      var (session, host) = try await hosts.startSession()
      for _ in 1...2 {
        host.close()
        try await hosts.waitForNoConnections()
        await clock.advance(by: .seconds(299))
        host = try hosts.reconnect(to: session, after: host)
        try await host.register(sessionID: session.id)
        _ = try await host.nextResume()
      }
      try await host.exchangeHeartbeats(40, on: clock)
      _ = try await session.send("hi")
      #expect(try await host.nextPrompt().text == "hi")
    }
  }

  /// The old connection is a bare one that never answers the daemon's close, so it can go on sending.
  @Test(.dependencies { $0.uuid = .incrementing })
  func newConnectionReplacesOldOneAndSilencesIt() async throws {
    // The session itself has the first ID.
    let (startID, promptID) = (UUID(1).uuidString, UUID(2).uuidString)
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let old = try silentWebSocket(path: "/host", port: hosts.port, token: credentials.token.rawValue)
      defer { close(old) }
      sendMessage(#"{"type":"register","protocolVersion":1,"sessionId":"\#(credentials.sessionID)"}"#, on: old)
      sendMessage(#"{"type":"event","seq":1,"commandId":"\#(startID)","event":{"type":"sessionStarted"}}"#, on: old)
      let session = try await starting.value
      let events = try await session.send("hi")

      let host = TestHost(port: hosts.port, token: credentials.token, lastSeq: 1)
      try await host.register(sessionID: session.id)
      _ = try await host.nextResume()
      sendMessage(#"{"type":"event","seq":2,"commandId":"\#(promptID)","event":{"type":"textDelta","text":"old"}}"#, on: old)
      sendMessage(#"{"type":"diagnostic","severity":"error","message":"old"}"#, on: old)
      sendMessage("not json", on: old)
      try await hosts.waitForConnections(1)

      let prompt = DaemonMessage.Command(id: promptID, command: .sendPrompt(.init(text: "hi")))
      try await host.send(.textDelta(.init(text: "new")), answering: prompt)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: prompt)
      #expect(try await Self.collect(events) == [.text("new")])
      #expect(hosts.log.warnings == [])
    }
  }

  @Test
  func replacedConnectionIsNotClosedNormally() async throws {
    try await withHosts { hosts in
      let (session, old) = try await hosts.startSession()
      let host = try hosts.reconnect(to: session, after: old)
      try await host.register(sessionID: session.id)
      #expect(try await old.closure().code == 1001)
      _ = try await session.send("hi")
      #expect(try await host.nextPrompt().text == "hi")
    }
  }

  @Test
  func lostConnectionDuringStartFailsAtStartLimit() async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID)
      _ = try await host.nextCommand()
      host.close()
      try await hosts.waitForNoConnections()
      await clock.advance(by: HostSession.startLimit)
      let reason = "The host connected, but didn't start the session within 15 seconds."
      await #expect(throws: AgentSessionError.startFailed(reason: reason)) { try await starting.value }
      try await hosts.expectCleanEnd(credentials, reason: reason)
    }
  }

  @Test
  func exitAfterLostConnectionGivesExitCodeOfFailedStart() async throws {
    try await withHosts(clock: TestClock()) { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID)
      _ = try await host.nextCommand()
      host.close()
      try await hosts.waitForNoConnections()
      hosts.provisioner.process(for: credentials.sessionID)?.exit(.exited(code: 3))
      await #expect(throws: AgentSessionError.startFailed(reason: "The host exited with code 3.")) { try await starting.value }
      try await hosts.expectCleanEnd(credentials, reason: "The host exited with code 3.")
    }
  }

  @Test
  func exitBeforeRegisteringFailsStart() async throws {
    try await withHosts(clock: TestClock()) { hosts in
      let (starting, credentials) = try await hosts.launch()
      hosts.provisioner.process(for: credentials.sessionID)?.exit(.exited(code: 3))
      await #expect(throws: AgentSessionError.startFailed(reason: "The host exited with code 3.")) { try await starting.value }
      try await hosts.expectCleanEnd(credentials, reason: "The host exited with code 3.")
    }
  }

  @Test(arguments: [
    (false, "The host didn't connect within 15 seconds."),
    (true, "The host connected, but didn't start the session within 15 seconds."),
  ])
  func startFailsAfterFifteenSeconds(registers: Bool, reason: String) async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      if registers {
        try await host.register(sessionID: credentials.sessionID)
        _ = try await host.nextCommand()
      }
      await clock.advance(by: .milliseconds(14_900))
      #expect(!hosts.log.text.contains("Session ended"))
      #expect(hosts.provisioner.process(for: credentials.sessionID)?.isRunning == true)

      await clock.advance(by: .milliseconds(100))
      await #expect(throws: AgentSessionError.startFailed(reason: reason)) { try await starting.value }
      try await hosts.expectCleanEnd(credentials, reason: reason)
    }
  }

  @Test
  func heartbeatsKeepQuietHostConnected() async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (session, host) = try await hosts.startSession()
      try await host.exchangeHeartbeats(40, on: clock)
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      try await host.exchangeHeartbeats(40, on: clock)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [])
      #expect(hosts.log.warnings == [])
    }
  }

  /// The host is a bare connection that answers nothing, not even a close.
  @Test(.dependencies { $0.uuid = .incrementing })
  func silentHostIsDroppedAfterThirtySecondsAndCanReturn() async throws {
    // The session itself has the first ID.
    let (startID, promptID) = (UUID(1).uuidString, UUID(2).uuidString)
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (starting, credentials) = try await hosts.launch()
      let silent = try silentWebSocket(path: "/host", port: hosts.port, token: credentials.token.rawValue)
      defer { close(silent) }
      sendMessage(#"{"type":"register","protocolVersion":1,"sessionId":"\#(credentials.sessionID)"}"#, on: silent)
      sendMessage(#"{"type":"event","seq":1,"commandId":"\#(startID)","event":{"type":"sessionStarted"}}"#, on: silent)
      let session = try await starting.value
      var events = try await session.send("hi").makeAsyncIterator()
      sendMessage(#"{"type":"event","seq":2,"commandId":"\#(promptID)","event":{"type":"textDelta","text":"one "}}"#, on: silent)
      #expect(try await events.next() == .text("one "))

      await clock.advance(by: .seconds(29))
      try await hosts.waitForConnections(1)
      #expect(hosts.log.warnings == [])

      await clock.advance(by: .seconds(1))
      let closing = try await ContinuousClock().measure { try await hosts.waitForNoConnections() }
      // A close that waited for an answer would take 3 seconds.
      #expect(closing < .seconds(2))
      #expect(hosts.log.warnings.contains { $0.contains("Dropping a silent host's connection") && $0.contains(session.id) })

      let host = TestHost(port: hosts.port, token: credentials.token, lastSeq: 2)
      try await host.register(sessionID: session.id)
      #expect(try await host.nextResume() == 2)
      let (_, command) = try await host.nextPrompt()
      try await host.send(.textDelta(.init(text: "two")), answering: command)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await events.next() == .text("two"))
      #expect(try await events.next() == nil)
    }
  }

  @Test
  func connectionThatNeverRegistersIsDropped() async throws {
    let clock = TestClock()
    try await withHosts(clock: clock) { hosts in
      let (session, host) = try await hosts.startSession()
      host.close()
      try await hosts.waitForNoConnections()
      let token = try #require(hosts.token(for: session))
      let silent = try silentWebSocket(path: "/host", port: hosts.port, token: token.rawValue)
      defer { close(silent) }
      try await hosts.waitForConnections(1)
      // The daemon may start counting just after the first advance.
      await clock.advance(by: HostConnection.silenceLimit)
      await clock.advance(by: HostConnection.silenceLimit)
      try await hosts.waitForNoConnections()
    }
  }

  @Test(arguments: [true, false])
  func deadHostEndsSessionOnce(exitsFirst: Bool) async throws {
    try await withHosts(clock: TestClock()) { hosts in
      let (session, host) = try await hosts.startSession()
      let credentials = try #require(hosts.provisioner.allCredentials.first)
      let process = try #require(hosts.provisioner.process(for: session.id))
      let events = try await session.send("hi")
      _ = try await host.nextPrompt()

      if !exitsFirst {
        host.close()
        try await hosts.waitForNoConnections()
      }
      process.exit(.killed(signal: SIGKILL))
      let reason = "The host was killed by signal 9."
      await #expect(throws: AgentSessionError.ended(reason: reason)) { try await Self.collect(events) }
      if exitsFirst { host.close() }
      try await hosts.waitForNoConnections()
      try await hosts.log.waitFor("Host exited")
      try await hosts.expectCleanEnd(credentials, reason: reason)
      let warnings = hosts.log.warnings.filter { !$0.contains("Lost a host's connection") }
      #expect(warnings.count == 1)
      #expect(warnings.first?.contains("Host exited") == true)
      #expect(warnings.first?.contains(session.id) == true)
    }
  }

  @Test
  func failureLeavesOtherSessionRunning() async throws {
    try await withHosts(clock: TestClock()) { hosts in
      let (doomed, _) = try await hosts.startSession()
      let (session, host) = try await hosts.startSession()
      let failing = try await doomed.send("hi")
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      hosts.provisioner.process(for: doomed.id)?.exit(.exited(code: 1))
      await #expect(throws: AgentSessionError.ended(reason: "The host exited with code 1.")) { try await Self.collect(failing) }

      try await host.send(.textDelta(.init(text: "fine")), answering: command)
      try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
      #expect(try await Self.collect(events) == [.text("fine")])
    }
  }

  @Test
  func malformedMessageEndsSession() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      try await host.send(.string(#"{"type":"event"}"#))
      let reason = "The host sent a malformed message."
      #expect(try await host.closure() == .init(code: 1007, reason: reason))
      await session.waitUntilEnded()
      await #expect(throws: AgentSessionError.ended(reason: reason)) { try await session.send("hi") }
      try await hosts.log.waitFor("Host exited")
      #expect(hosts.log.warnings.count == 1)
      #expect(hosts.log.warnings.first?.contains(reason) == true)
      #expect(hosts.log.warnings.first?.contains(session.id) == true)
    }
  }

  @Test
  func acceptsMessageOfSixtyFourKilobytes() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      let message = { (text: String) in
        #"{"type":"event","seq":2,"commandId":"\#(command.id)","event":{"type":"textDelta","text":"\#(text)"}}"#
      }
      let text = String(repeating: "a", count: (1 << 16) - message("").utf8.count)
      try await host.send(.string(message(text)))
      var iterator = events.makeAsyncIterator()
      #expect(try await iterator.next() == .text(text))
    }
  }

  @Test
  func endingSessionFailsTurnAndClosesConnection() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let token = try #require(hosts.token(for: session))
      let events = try await session.send("hi")
      _ = try await host.nextPrompt()
      await session.end(reason: "Out of ink")
      await #expect(throws: AgentSessionError.ended(reason: "Out of ink")) { try await Self.collect(events) }
      await session.waitUntilEnded()
      #expect(hosts.provisioner.process(for: session.id)?.isRunning == false)
      #expect(try await host.closure().code == 1000)
      #expect(await hosts.accepts(token) == false)
      try await hosts.log.waitFor("Host exited")
      #expect(hosts.log.warnings == [])
    }
  }

  @Test
  func endingSessionDropsHostThatStoppedResponding() async throws {
    try await withHosts { hosts in
      let client = try await DaemonClient(settings: ConnectionSettings(port: hosts.port, token: testToken))
      // URLSession answers the daemon's close only while something is receiving, and nothing is.
      let (session, host) = try await hosts.startSession()
      #expect(try await client.status().hosts == 1)
      await session.end(reason: "Out of ink")
      try await hosts.waitForNoConnections()
      host.close()
    }
  }

  @Test
  func cancellingStartRevokesToken() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      #expect(await hosts.accepts(credentials.token))
      starting.cancel()
      await #expect(throws: CancellationError.self) { try await starting.value }
      #expect(hosts.provisioner.process(for: credentials.sessionID)?.isRunning == false)
      #expect(await hosts.accepts(credentials.token) == false)
    }
  }

  @Test
  func sessionEndedDuringLaunchWaitsForItsHostToStop() async throws {
    let log = LogRecorder()
    let session = HostSession(id: "s1", store: TestHostMessageStore(), clock: ContinuousClock(), uuid: .incrementing, logger: log.logger) {}
    let process = TestHostProcess()
    let (launched, launch) = AsyncStream<Never>.makeStream()
    let (launching, continuation) = AsyncStream<Void>.makeStream()
    let starting = Task {
      try await session.start {
        continuation.yield()
        for await _ in launched {}
        return process
      }
    }
    _ = await launching.first { true }
    await session.end(reason: "Out of ink")
    let ended = Task {
      await session.waitUntilEnded()
      return process.isRunning
    }
    try await Task.sleep(for: .milliseconds(50))
    launch.finish()
    #expect(await ended.value == false)
    await #expect(throws: AgentSessionError.startFailed(reason: "Out of ink")) { try await starting.value }
  }

  @Test
  func launchesNothingOnceSessionHasEnded() async throws {
    let session = HostSession(id: "s1", store: TestHostMessageStore(), clock: ContinuousClock(), uuid: .incrementing, logger: LogRecorder().logger) {}
    await session.end(reason: "Out of ink")
    await #expect(throws: AgentSessionError.startFailed(reason: "Out of ink")) {
      try await session.start {
        Issue.record("Launched a host")
        return TestHostProcess()
      }
    }
    await session.waitUntilEnded()
  }

  @Test
  func unencodableCommandIsLoggedWithoutItsText() async throws {
    try await withIssueReporters([LogIssueReporter()]) {
      try await withHosts { hosts in
        let sessionID = try await sendUnencodableCommand(hosts)
        let entry = try #require(hosts.log.text.split(separator: "\n").first { $0.contains("Couldn't encode a message") })
        #expect(entry.hasPrefix("error "))
        #expect(entry.contains("TitanDaemon/HostConnection.swift:"))
        #expect(entry.contains(sessionID))
        #expect(!hosts.log.text.contains(Self.unencodableText))
      }
    }
  }

  /// The known-issue block must surround the daemon, because the daemon's tasks inherit it when they start.
  @Test
  func knownIssueCatchesDiagnosticFromServerTasks() async throws {
    try await withKnownIssue {
      try await withHosts { hosts in _ = try await sendUnencodableCommand(hosts) }
    } matching: { issue in
      issue.comments.contains { $0.rawValue.contains("Couldn't encode a message for a host.") }
    }
  }

  @Test
  func reportsHostDiagnosticInAnyStateWithoutDisturbingCommand() async throws {
    try await withIssueReporters([LogIssueReporter()]) {
      try await withHosts { hosts in
        let (starting, credentials) = try await hosts.launch()
        let host = TestHost(port: hosts.port, token: credentials.token)
        try await host.register(sessionID: credentials.sessionID)
        let start = try await host.nextCommand()
        try await host.send(.diagnostic(.init(severity: .warning, message: "while starting", file: "src/session.ts", line: 42)))
        try await host.send(.sessionStarted, answering: start)
        let session = try await starting.value
        try await host.send(.diagnostic(.init(severity: .error, message: "while idle", file: "src/session.ts")))

        let events = try await session.send("hi")
        let (_, command) = try await host.nextPrompt()
        try await host.send(.textDelta(.init(text: "still ")), answering: command)
        try await host.send(.diagnostic(.init(severity: .unknown("critical"), message: "during a turn")))
        try await host.send(.textDelta(.init(text: "here")), answering: command)
        try await host.send(.turnEnd(.init(reason: .completed)), answering: command)
        #expect(try await Self.collect(events) == [.text("still "), .text("here")])

        let entries = hosts.log.warnings
        #expect(entries.count == 3)
        for (entry, text) in zip(
          entries,
          [
            "warning Host diagnostic at src/session.ts:42: while starting ",
            "error Host diagnostic at src/session.ts: while idle ",
            "error Host diagnostic: during a turn ",
          ]
        ) {
          #expect(entry.hasPrefix(text))
          #expect(entry.contains(session.id))
        }
      }
    }
  }

  /// `withHosts` checks that the log has no token.
  @Test
  func redactsTokenInHostDiagnostic() async throws {
    try await withIssueReporters([LogIssueReporter()]) {
      try await withHosts { hosts in
        let (session, host) = try await hosts.startSession()
        let token = try #require(hosts.token(for: session)).rawValue
        try await host.send(.diagnostic(.init(severity: .error, message: "sent \(token).", file: "src/\(token).ts", line: 1)))
        try await hosts.log.waitFor("Host diagnostic at src/<token>.ts:1: sent <token>.")
      }
    }
  }

  private static let unencodableText = "invisible ink"

  /// Returns the session's ID once its host has received a later command.
  private func sendUnencodableCommand(_ hosts: Hosts) async throws -> String {
    let (session, host) = try await hosts.startSession()
    _ = await (session as? HostSession)?
      .issue(
        .init(id: "unencodable", command: .unknown(["text": .string(Self.unencodableText), "number": .double(.nan)]))
      )
    _ = try await session.send("hi")
    #expect(try await host.nextPrompt().text == "hi")
    return session.id
  }

  /// Runs a daemon that starts sessions on hosts played by `body`, then checks that every host is stopped and no token was logged.
  private func withHosts(clock: any Clock<Duration> = ContinuousClock(), _ body: (Hosts) async throws -> Void) async throws {
    let log = LogRecorder()
    let tokens = InMemoryHostTokenStore()
    let provisioner = TestHostProvisioner()
    try await withDependencies {
      $0.continuousClock = clock
      $0.suspendingClock = clock
    } operation: {
      let launcher = HostSessionLauncher(tokens: tokens, store: TestHostMessageStore(), provisioner: provisioner, logger: log.logger)
      try await withDaemon(hostTokens: tokens, launcher: launcher, logger: log.logger) { port in
        let hosts = Hosts(port: port, provisioner: provisioner, launcher: launcher, log: log)
        let result = await Result { try await body(hosts) }
        // The daemon doesn't know about these sessions, and losing a connection doesn't end one.
        for session in hosts.sessions.withLock({ $0 }) { await session.end(reason: "The test is over.") }
        try result.get()
      }
    }
    #expect(!provisioner.allCredentials.isEmpty)
    for process in provisioner.allProcesses {
      _ = await process.waitUntilExit()
    }
    for credentials in provisioner.allCredentials {
      #expect(log.text.contains(credentials.sessionID))
      #expect(!log.text.contains(credentials.token.rawValue))
    }
  }

  private static func collect(_ events: AsyncThrowingStream<AgentEvent, any Error>) async throws -> [AgentEvent] {
    try await events.reduce(into: []) { $0.append($1) }
  }
}

private final class Hosts: Sendable {
  let port: Int
  let provisioner: TestHostProvisioner
  let log: LogRecorder
  let sessions = Mutex<[any AgentSession]>([])
  private let launcher: HostSessionLauncher

  init(port: Int, provisioner: TestHostProvisioner, launcher: HostSessionLauncher, log: LogRecorder) {
    self.port = port
    self.provisioner = provisioner
    self.launcher = launcher
    self.log = log
  }

  func token(for session: any AgentSession) -> HostToken? {
    provisioner.allCredentials.first { $0.sessionID == session.id }?.token
  }

  /// Begins starting a session, which waits for a host with the returned credentials.
  func launch() async throws -> (starting: Task<any AgentSession, any Error>, credentials: HostCredentials) {
    let starting = Task {
      try await launcher.start { session in sessions.withLock { $0.append(session) } }
    }
    return (starting, try await provisioner.nextLaunch())
  }

  func startSession() async throws -> (any AgentSession, TestHost) {
    let (starting, credentials) = try await launch()
    let host = TestHost(port: port, token: credentials.token)
    try await host.start(sessionID: credentials.sessionID)
    return (try await starting.value, host)
  }

  /// Another connection for the session's host, which hasn't registered yet.
  func reconnect(to session: any AgentSession, after previous: TestHost) throws -> TestHost {
    TestHost(port: port, token: try #require(token(for: session)), after: previous)
  }

  func waitForNoConnections() async throws {
    try await waitForConnections(0)
  }

  func waitForConnections(_ count: Int) async throws {
    let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
    while try await client.status().hosts != count {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  /// Checks that the host is stopped, its token is revoked, and the end is logged once.
  func expectCleanEnd(_ credentials: HostCredentials, reason: String) async throws {
    let process = try #require(provisioner.process(for: credentials.sessionID))
    _ = await process.waitUntilExit()
    #expect(await accepts(credentials.token) == false)
    let ends = log.text.split(separator: "\n").filter { $0.contains("Session ended") && $0.contains(credentials.sessionID) }
    #expect(ends.count == 1)
    #expect(ends.first?.contains(reason) == true)
  }

  func accepts(_ token: HostToken) async -> Bool {
    await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(token.rawValue)") == 101
  }
}
