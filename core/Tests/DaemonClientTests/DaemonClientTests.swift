import ClientProtocol
import DependenciesTestSupport
import Foundation
import Synchronization
import Testing

@testable import DaemonClient

@Suite(.dependencies { $0.uuid = .incrementing })
struct DaemonClientTests {
  private let socket = FakeSocket()
  private let firstID = "00000000-0000-0000-0000-000000000000"
  private let secondID = "00000000-0000-0000-0000-000000000001"

  @Test
  func matchesRepliesByID() async throws {
    let client = try await makeClient()
    async let first = client.status()
    try await socket.waitForSentCount(1)
    async let second = client.status()
    try await socket.waitForSentCount(2)

    try socket.deliver(.reply(.init(id: secondID, result: .status(status(uptime: 2)))))
    try socket.deliver(.reply(.init(id: firstID, result: .status(status(uptime: 1)))))

    #expect(try await first.uptime == 1)
    #expect(try await second.uptime == 2)
  }

  @Test
  func errorReplyFailsItsQueryOnly() async throws {
    let client = try await makeClient()
    let refused = Task { try await client.send(.unknown(type: "later")) }
    try await socket.waitForSentCount(1)
    try socket.deliver(.error(.init(id: firstID, code: .unsupported, message: "No")))
    await #expect(throws: DaemonClientError.refused(code: .unsupported, message: "No")) { try await refused.value }

    async let next = client.status()
    try await socket.waitForSentCount(2)
    try socket.deliver(.reply(.init(id: secondID, result: .status(status(uptime: 3)))))
    #expect(try await next.uptime == 3)
  }

  @Test
  func droppedConnectionEndsWaitingAndLaterQueries() async throws {
    let client = try await makeClient()
    let waiting = Task { try await client.status() }
    try await socket.waitForSentCount(1)
    socket.close()
    await #expect(throws: DaemonClientError.disconnected) { try await waiting.value }
    await #expect(throws: DaemonClientError.disconnected) { try await client.status() }
  }

  @Test
  func unreadableReplyEndsConnection() async throws {
    let client = try await makeClient()
    let waiting = Task { try await client.status() }
    try await socket.waitForSentCount(1)
    socket.deliver("not json")
    await #expect(throws: DaemonClientError.unexpectedReply) { try await waiting.value }
  }

  @Test
  func cancellingQueryStopsWaiting() async throws {
    let client = try await makeClient()
    let query = Task { try await client.status() }
    try await socket.waitForSentCount(1)
    query.cancel()
    await #expect(throws: CancellationError.self) { try await query.value }
  }

  @Test
  func startsSession() async throws {
    let client = try await makeClient()
    async let id = client.startSession()
    try await socket.waitForSentCount(1)
    try socket.deliver(.reply(.init(id: firstID, result: .sessionStarted(.init(sessionID: "s1")))))
    #expect(try await id == "s1")
  }

  @Test
  func streamsReplyWhileAnsweringOtherRequests() async throws {
    let client = try await makeClient()
    var reply = await client.sendPrompt("hi", sessionID: "s1").makeAsyncIterator()
    try await socket.waitForSentCount(1)
    try socket.deliver(.update(.init(id: firstID, text: "one")))
    #expect(try await reply.next() == "one")

    async let status = client.status()
    try await socket.waitForSentCount(2)
    try socket.deliver(.reply(.init(id: secondID, result: .status(self.status(uptime: 1)))))
    #expect(try await status.uptime == 1)

    try socket.deliver(.update(.init(id: firstID, text: "two")))
    try socket.deliver(.reply(.init(id: firstID, result: .turnCompleted)))
    #expect(try await reply.next() == "two")
    #expect(try await reply.next() == nil)
  }

  @Test
  func failedTurnThrowsAfterItsText() async throws {
    let client = try await makeClient()
    var reply = await client.sendPrompt("hi", sessionID: "s1").makeAsyncIterator()
    try await socket.waitForSentCount(1)
    try socket.deliver(.update(.init(id: firstID, text: "one")))
    try socket.deliver(.error(.init(id: firstID, code: .turnFailed, message: "No")))
    #expect(try await reply.next() == "one")
    await #expect(throws: DaemonClientError.refused(code: .turnFailed, message: "No")) { try await reply.next() }
  }

  @Test
  func droppedConnectionEndsStreamWithError() async throws {
    let client = try await makeClient()
    var reply = await client.sendPrompt("hi", sessionID: "s1").makeAsyncIterator()
    try await socket.waitForSentCount(1)
    try socket.deliver(.update(.init(id: firstID, text: "one")))
    #expect(try await reply.next() == "one")
    socket.close()
    await #expect(throws: DaemonClientError.disconnected) { try await reply.next() }

    var later = await client.sendPrompt("hi", sessionID: "s1").makeAsyncIterator()
    await #expect(throws: DaemonClientError.disconnected) { try await later.next() }
  }

  @Test
  func streamKeepsConnectionOpenWithoutClient() async throws {
    var client: DaemonClient? = try await makeClient()
    var reply = try #require(await client?.sendPrompt("hi", sessionID: "s1")).makeAsyncIterator()
    client = nil
    try await socket.waitForSentCount(1)
    try socket.deliver(.update(.init(id: firstID, text: "one")))
    #expect(try await reply.next() == "one")
  }

  @Test
  func unreachableDaemon() async throws {
    // Port 1 is reserved, so nothing listens on it.
    let settings = ConnectionSettings(port: 1, token: ClientToken(rawValue: "secret")!)
    await #expect(throws: DaemonClientError.unreachable(port: 1)) { try await DaemonClient(settings: settings) }
  }

  private func makeClient() async throws -> DaemonClient {
    try await DaemonClient(settings: ConnectionSettings(token: ClientToken(rawValue: "secret")!)) { _ in socket }
  }

  private func status(uptime: Int) -> DaemonStatus {
    DaemonStatus(version: "0.1.0", pid: 1, uptime: uptime, clients: 1, hosts: 0)
  }
}

private final class FakeSocket: DaemonSocket {
  private let incoming = AsyncThrowingStream<String, any Error>.makeStream()
  private let sent = Mutex(0)

  func send(_ text: String) async throws {
    sent.withLock { $0 += 1 }
  }

  func receive() async throws -> String {
    for try await text in incoming.stream { return text }
    throw URLError(.networkConnectionLost)
  }

  func close() {
    incoming.continuation.finish()
  }

  func deliver(_ text: String) {
    incoming.continuation.yield(text)
  }

  func deliver(_ reply: ClientReply) throws {
    deliver(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
  }

  func waitForSentCount(_ count: Int) async throws {
    while sent.withLock({ $0 }) < count {
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}
