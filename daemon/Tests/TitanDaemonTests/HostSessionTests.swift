import ClientProtocol
import DaemonClient
import DependenciesTestSupport
import Foundation
import HostProtocol
import Testing

@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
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
      #expect(hosts.log.text.contains(refusal.reason))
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

  @Test(arguments: [
    (HostProtocolConstants.protocolVersion, 1008, HostRefusal.alreadyConnected),
    (99, 4001, HostRefusal.unsupportedVersion(99)),
  ])
  func refusesSecondConnectionWithoutDisturbingFirst(version: Int, code: Int, refusal: HostRefusal) async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()

      let second = TestHost(port: hosts.port, token: try #require(hosts.token(for: session)))
      try await second.register(sessionID: session.id, protocolVersion: version)
      #expect(try await second.closure() == .init(code: code, reason: refusal.reason))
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
      #expect(error?.localizedDescription == "The session couldn't start: \(reason)")
      #expect(hosts.log.text.contains(reason))
      #expect(await hosts.accepts(credentials.token) == false)
    }
  }

  @Test
  func refusalReasonsFitInWebSocketClose() {
    let refusals: [HostRefusal] = [.notRegistered, .wrongSession, .alreadyConnected, .sessionEnded, .unsupportedVersion(.min)]
    for refusal in refusals {
      #expect(refusal.reason.utf8.count <= 123)
    }
  }

  @Test
  func lostConnectionFailsTurnAndEndsSession() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let token = try #require(hosts.token(for: session))
      let events = try await session.send("hi")
      let (_, command) = try await host.nextPrompt()
      try await host.send(.textDelta(.init(text: "partial")), answering: command)
      host.close()

      let ended = AgentSessionError.ended(reason: "The host's connection closed.")
      await #expect(throws: ended) { try await Self.collect(events) }
      await session.waitUntilEnded()
      await #expect(throws: ended) { try await session.send("again") }
      #expect(await hosts.accepts(token) == false)
      #expect(hosts.log.text.contains("The host's connection closed."))
    }
  }

  @Test
  func lostConnectionFailsStart() async throws {
    try await withHosts { hosts in
      let (starting, credentials) = try await hosts.launch()
      let host = TestHost(port: hosts.port, token: credentials.token)
      try await host.register(sessionID: credentials.sessionID)
      _ = try await host.nextCommand()
      host.close()
      await #expect(throws: AgentSessionError.startFailed(reason: "The host's connection closed.")) { try await starting.value }
      #expect(await hosts.accepts(credentials.token) == false)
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
    }
  }

  @Test
  func endingSessionFailsTurnAndClosesConnection() async throws {
    try await withHosts { hosts in
      let (session, host) = try await hosts.startSession()
      let token = try #require(hosts.token(for: session))
      let events = try await session.send("hi")
      _ = try await host.nextPrompt()
      await session.end()
      await #expect(throws: AgentSessionError.ended(reason: "The daemon ended it.")) { try await Self.collect(events) }
      await session.waitUntilEnded()
      #expect(try await host.closure().code == 1000)
      #expect(await hosts.accepts(token) == false)
    }
  }

  @Test
  func endingSessionDropsHostThatStoppedResponding() async throws {
    try await withHosts { hosts in
      let client = try await DaemonClient(settings: ConnectionSettings(port: hosts.port, token: testToken))
      // URLSession answers the daemon's close only while something is receiving, and nothing is.
      let (session, host) = try await hosts.startSession()
      #expect(try await client.status().hosts == 1)
      await session.end()
      while try await client.status().hosts > 0 {
        try await Task.sleep(for: .milliseconds(5))
      }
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
      #expect(await hosts.accepts(credentials.token) == false)
    }
  }

  /// Runs a daemon that starts sessions on hosts played by `body`, then checks that no token was logged.
  private func withHosts(_ body: (Hosts) async throws -> Void) async throws {
    let log = LogRecorder()
    let tokens = InMemoryHostTokenStore()
    let provisioner = TestHostProvisioner()
    let launcher = HostSessionLauncher(tokens: tokens, provisioner: provisioner, logger: log.logger)
    try await withDaemon(hostTokens: tokens, launcher: launcher, logger: log.logger) { port in
      try await body(Hosts(port: port, provisioner: provisioner, launcher: launcher, log: log))
    }
    #expect(!provisioner.allCredentials.isEmpty)
    for credentials in provisioner.allCredentials {
      #expect(log.text.contains(credentials.sessionID))
      #expect(!log.text.contains(credentials.token.rawValue))
    }
  }

  private static func collect(_ events: AsyncThrowingStream<AgentEvent, any Error>) async throws -> [AgentEvent] {
    try await events.reduce(into: []) { $0.append($1) }
  }
}

private struct Hosts: Sendable {
  let port: Int
  let provisioner: TestHostProvisioner
  let launcher: HostSessionLauncher
  let log: LogRecorder

  func token(for session: any AgentSession) -> HostToken? {
    provisioner.allCredentials.first { $0.sessionID == session.id }?.token
  }

  /// Begins starting a session, which waits for a host with the returned credentials.
  func launch() async throws -> (starting: Task<any AgentSession, any Error>, credentials: HostCredentials) {
    let starting = Task { try await launcher.start() }
    return (starting, try await provisioner.nextLaunch())
  }

  func startSession() async throws -> (any AgentSession, TestHost) {
    let (starting, credentials) = try await launch()
    let host = TestHost(port: port, token: credentials.token)
    try await host.start(sessionID: credentials.sessionID)
    return (try await starting.value, host)
  }

  func accepts(_ token: HostToken) async -> Bool {
    await upgradeStatus(path: "/host", port: port, authorization: "Bearer \(token.rawValue)") == 101
  }
}
