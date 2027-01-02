import ClientProtocol
import DaemonClient
import DependenciesTestSupport
import Foundation
import Testing

@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
struct PromptTests {
  private let launcher = FakeSessionLauncher()

  @Test
  func answersStatusWhilePromptIsStreaming() async throws {
    try await withClient { client, _ in
      let id = try await client.startSession()
      let session = try await launcher.nextSession()
      var reply = await client.sendPrompt("hi", sessionID: id).makeAsyncIterator()
      #expect(try await session.nextPrompt() == "hi")
      session.reply("one")
      #expect(try await reply.next() == "one")

      #expect(try await client.status().clients == 1)

      session.reply("two")
      session.completeTurn()
      #expect(try await reply.next() == "two")
      #expect(try await reply.next() == nil)
    }
  }

  @Test
  func refusesPromptWhileSessionIsBusy() async throws {
    try await withClient { client, _ in
      let id = try await client.startSession()
      let session = try await launcher.nextSession()
      var first = await client.sendPrompt("first", sessionID: id).makeAsyncIterator()
      _ = try await session.nextPrompt()

      await expectFailure(.busySession) { try await send("second", to: id, on: client) }

      session.reply("still going")
      session.completeTurn()
      #expect(try await first.next() == "still going")
      #expect(try await first.next() == nil)
    }
  }

  @Test
  func sessionAcceptsPromptAfterFailedTurn() async throws {
    try await withClient { client, _ in
      let id = try await client.startSession()
      let session = try await launcher.nextSession()
      async let failed: Void = expectFailure(.turnFailed) { try await send("first", to: id, on: client) }
      _ = try await session.nextPrompt()
      session.failTurn(reason: "Out of ink")
      await failed

      async let reply = send("second", to: id, on: client)
      _ = try await session.nextPrompt()
      session.reply("fine")
      session.completeTurn()
      #expect(try await reply == "fine")
    }
  }

  @Test
  func reportsFailedLaunch() async throws {
    let launcher = FakeSessionLauncher(failure: AgentSessionError.ended(reason: "No host"))
    try await withClient(launcher: launcher) { client, _ in
      await expectFailure(.launchFailed) { try await client.startSession() }
    }
  }

  @Test
  func sessionThatDiesMidTurnFailsTurnAndIsForgotten() async throws {
    try await withClient { client, _ in
      let id = try await client.startSession()
      let session = try await launcher.nextSession()
      async let failed: Void = expectFailure(.turnFailed) { try await send("hi", to: id, on: client) }
      _ = try await session.nextPrompt()
      session.die(reason: "Crashed")
      await failed
      await expectFailure(.unknownSession) { try await send("again", to: id, on: client) }
    }
  }

  @Test
  func forgetsSessionThatDiesWhileIdle() async throws {
    let sessions = RunningSessions(launcher: launcher)
    let id = try await sessions.start().id
    #expect(await sessions.session(id: id) != nil)
    try await launcher.nextSession().die(reason: "Crashed")
    while await sessions.session(id: id) != nil {
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  @Test
  func turnOutlivesClientThatLeaves() async throws {
    try await withClient { client, port in
      let leaving = try await connect(to: port)
      let id = try await leaving.startSession()
      let session = try await launcher.nextSession()
      var abandoned = await leaving.sendPrompt("first", sessionID: id).makeAsyncIterator()
      _ = try await session.nextPrompt()
      session.reply("one")
      #expect(try await abandoned.next() == "one")
      await leaving.close()
      while try await client.status().clients > 1 {
        try await Task.sleep(for: .milliseconds(5))
      }

      await expectFailure(.busySession) { try await send("too soon", to: id, on: client) }
      session.reply("dropped")
      session.completeTurn()

      async let reply = send("second", to: id, on: client)
      #expect(try await session.nextPrompt() == "second")
      session.reply("two")
      session.completeTurn()
      #expect(try await reply == "two")
    }
  }

  @Test
  func stoppingDaemonSendsErrorsOfRunningTurns() async throws {
    let turns = try await withDaemon(launcher: launcher) { port in
      var turns: [(client: DaemonClient, session: FakeSession, reply: Task<String, any Error>)] = []
      for _ in 1...10 {
        let client = try await connect(to: port)
        let id = try await client.startSession()
        let session = try await launcher.nextSession()
        let reply = Task { try await send("hi", to: id, on: client) }
        _ = try await session.nextPrompt()
        turns.append((client, session, reply))
      }
      // The errors come after a backlog, so a daemon that doesn't wait for them closes the connections first.
      for turn in turns {
        for _ in 1...2000 { turn.session.reply("a") }
      }
      return turns
    }
    let ended = AgentSessionError.ended(reason: RunningSessions.shutdownReason)
    for (client, session, reply) in turns {
      let failure = DaemonClientError.refused(code: .turnFailed, message: ended.localizedDescription)
      await #expect(throws: failure) { try await reply.value }
      await #expect(throws: ended) { try await session.send("late") }
      await #expect(throws: DaemonClientError.disconnected) { try await client.status() }
    }
  }

  @Test
  func stoppingDaemonGivesUpOnClientThatStoppedReading() async throws {
    let peer = try await withDaemon(launcher: launcher) { port in
      let peer = try await silentWebSocket(path: "/client", port: port, token: testToken.rawValue)
      sendMessage(#"{"type":"command","id":"c1","command":{"type":"startSession"}}"#, on: peer)
      let session = try await launcher.nextSession()
      sendMessage(#"{"type":"command","id":"c2","command":{"type":"sendPrompt","sessionId":"session-1","text":"hi"}}"#, on: peer)
      _ = try await session.nextPrompt()
      // More than the socket's buffers hold, so the turn's error can't be sent.
      let text = String(repeating: "a", count: 1 << 20)
      for _ in 1...30 { session.reply(text) }
      return peer
    }
    close(peer)
  }

  private func withClient(launcher: FakeSessionLauncher? = nil, _ body: (DaemonClient, Int) async throws -> Void) async throws {
    try await withDaemon(launcher: launcher ?? self.launcher) { port in
      try await body(try await connect(to: port), port)
    }
  }

  private func connect(to port: Int) async throws -> DaemonClient {
    try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
  }

  private func send(_ text: String, to id: String, on client: DaemonClient) async throws -> String {
    try await client.sendPrompt(text, sessionID: id).reduce("", +)
  }

  private func expectFailure(_ code: ErrorCode, _ body: () async throws -> some Sendable) async {
    let error = await #expect(throws: DaemonClientError.self) { try await body() }
    guard case .refused(code, _) = error else {
      Issue.record("Expected \(code.rawValue), got \(String(describing: error))")
      return
    }
  }
}
