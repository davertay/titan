import ClientProtocol
import CustomDump
import DaemonEvents
import DependenciesTestSupport
import Foundation
import SQLiteData
import Synchronization
import Testing

@testable import DaemonClient
@testable import DaemonStore
@testable import DaemonSync
@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = TestClock()
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
final class CommandRetryTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let handler = SayHandler()
  private let clock = TestClock()
  private let port = LockIsolated(0)
  private let replies = ReplyDropper()

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func commandRunsOnceWhenItsReplyIsLost() async throws {
    try await withSayingDaemon {
      let client = try makeClient()
      let sending = Task { try await client.send(Say(text: "hi")) }
      try await waitForDroppedReply()
      #expect(handler.runs.count == 1)
      try await expectFirstResult(of: sending, from: client)
      await client.stop()
    }
  }

  @Test
  func commandRunsOnceWhenDaemonRestartsBeforeRetry() async throws {
    let client = try makeClient()
    let sending = try await withSayingDaemon {
      try await waitUntilConnected(client)
      let sending = Task { try await client.send(Say(text: "hi")) }
      try await waitForDroppedReply()
      return sending
    }
    #expect(handler.runs.count == 1)
    try await withSayingDaemon {
      try await expectFirstResult(of: sending, from: client)
      await client.stop()
    }
  }

  private func expectFirstResult(of sending: Task<CommandAccepted<Say.Result>, any Error>, from client: SyncClient) async throws {
    try await waitUntilConnected(client)
    let first = try await sending.value
    expectNoDifference(first, CommandAccepted(result: Say.Result(runs: 1), lastEvent: 1))
    #expect(try await lastCopiedEvent(in: client) == 1)
    #expect(handler.runs.count == 1)
    let another = try await client.send(Say(text: "another"))
    expectNoDifference(another, CommandAccepted(result: Say.Result(runs: 2), lastEvent: 2))
    #expect(try await lastCopiedEvent(in: client) == 2)
  }

  private func lastCopiedEvent(in client: SyncClient) async throws -> Int? {
    try await client.database.read { try SavedPosition.fetchOne($0)?.position.sequence }
  }

  private func withSayingDaemon<Result: Sendable>(_ body: () async throws -> Result) async throws -> Result {
    let file = DatabaseFile(url: folder.appending(path: "daemon/daemon.sqlite"))
    return try await withDaemon(databaseFile: file, eventTypes: [Said.self], commandHandlers: [handler]) {
      port.setValue($0)
      return try await body()
    }
  }

  private func makeClient() throws -> SyncClient {
    let copy = try SyncedCopy(file: folder.appending(path: "copy.sqlite"), eventTypes: [Said.self]) { _ in }
    return withDependencies {
      $0.continuousClock = clock
    } operation: {
      SyncClient(copy: copy) { [port, replies] in
        try await DaemonClient(settings: ConnectionSettings(port: port.value, token: testToken)) {
          DroppingSocket(socket: try await URLSessionSocket.connect($0), replies: replies)
        }
      }
    }
  }

  private func waitForDroppedReply() async throws {
    while !replies.hasDropped { try await Task.sleep(for: .milliseconds(1)) }
  }

  /// Advances the clock only as far as it takes.
  private func waitUntilConnected(_ client: SyncClient) async throws {
    while client.state.connection != .connected {
      await clock.advance(by: .milliseconds(50))
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}

/// Picks the first reply to a command.
private final class ReplyDropper: Sendable {
  private let dropped = Mutex(false)
  var hasDropped: Bool { dropped.withLock { $0 } }

  func drops(_ text: String) -> Bool {
    guard case .reply(let reply) = try? JSONDecoder().decode(ClientReply.self, from: Data(text.utf8)),
      case .commandAccepted = reply.result
    else { return false }
    return dropped.withLock { dropped in
      defer { dropped = true }
      return !dropped
    }
  }
}

/// Loses the connection in place of the reply, so the daemon has always run the command by then.
private struct DroppingSocket: DaemonSocket {
  let socket: any DaemonSocket
  let replies: ReplyDropper

  func send(_ text: String) async throws { try await socket.send(text) }
  func close() { socket.close() }

  func receive() async throws -> String {
    let text = try await socket.receive()
    guard !replies.drops(text) else {
      socket.close()
      throw URLError(.networkConnectionLost)
    }
    return text
  }
}
