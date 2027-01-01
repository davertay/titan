import ClientProtocol
import DaemonEvents
import DependenciesTestSupport
import Foundation
import JSONCoding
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
  func waitingUntilClosedReturnsReason() async throws {
    let client = try await makeClient()
    let waiting = Task { try await client.waitUntilClosed() }
    socket.deliver("not json")
    #expect(try await waiting.value == .unexpectedReply)
    #expect(try await client.waitUntilClosed() == .unexpectedReply)
  }

  @Test
  func cancellingWaitUntilClosedLeavesConnectionOpen() async throws {
    let client = try await makeClient()
    let waiting = Task { try await client.waitUntilClosed() }
    waiting.cancel()
    await #expect(throws: CancellationError.self) { try await waiting.value }
    async let status = client.status()
    try await socket.waitForSentCount(1)
    try socket.deliver(.reply(.init(id: firstID, result: .status(self.status(uptime: 1)))))
    #expect(try await status.uptime == 1)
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
  func sendsCommandAndDecodesItsResult() async throws {
    let client = try await makeClient()
    async let reply = client.send(AddNote(text: "hi"))
    try await socket.waitForSentCount(1)
    #expect(try socket.sentRequests() == [addNoteRequest(id: firstID)])
    try socket.deliver(accepted(id: firstID, result: ["id": 1], lastEvent: 7))
    #expect(try await reply == CommandAccepted(result: AddNote.Result(id: 1), lastEvent: 7))
  }

  @Test
  func sendsCommandWithGivenID() async throws {
    let client = try await makeClient()
    let id = try #require(UUID(uuidString: "11111111-2222-3333-4444-555555555555"))
    async let reply = client.send(AddNote(text: "hi"), id: id)
    try await socket.waitForSentCount(1)
    #expect(try socket.sentRequests() == [addNoteRequest(id: id.uuidString)])
    try socket.deliver(accepted(id: id.uuidString, result: ["id": 1]))
    #expect(try await reply.lastEvent == nil)
  }

  @Test
  func oneReplyAnswersEveryAttemptWithItsID() async throws {
    let client = try await makeClient()
    let id = UUID()
    async let first = client.send(AddNote(text: "hi"), id: id)
    async let second = client.send(AddNote(text: "hi"), id: id)
    try await socket.waitForSentCount(2)
    try socket.deliver(accepted(id: id.uuidString, result: ["id": 1], lastEvent: 7))
    #expect(try await first == second)
  }

  @Test
  func cancellingOneAttemptLeavesTheOtherWaiting() async throws {
    let client = try await makeClient()
    let id = UUID()
    let cancelled = Task { try await client.send(AddNote(text: "hi"), id: id) }
    try await socket.waitForSentCount(1)
    let retry = Task { try await client.send(AddNote(text: "hi"), id: id) }
    try await socket.waitForSentCount(2)
    cancelled.cancel()
    await #expect(throws: CancellationError.self) { try await cancelled.value }
    try socket.deliver(accepted(id: id.uuidString, result: ["id": 1], lastEvent: 7))
    #expect(try await retry.value.lastEvent == 7)
  }

  @Test
  func refusedCommandThrowsCodeAndMessage() async throws {
    let client = try await makeClient()
    let refused = Task { try await client.send(AddNote(text: "")) }
    try await socket.waitForSentCount(1)
    try socket.deliver(.error(.init(id: firstID, code: ErrorCode(rawValue: "emptyNote"), message: "No")))
    await #expect(throws: DaemonClientError.refused(code: ErrorCode(rawValue: "emptyNote"), message: "No")) { try await refused.value }
  }

  @Test
  func droppedConnectionEndsWaitingAndLaterCommands() async throws {
    let client = try await makeClient()
    let waiting = Task { try await client.send(AddNote(text: "hi")) }
    try await socket.waitForSentCount(1)
    socket.close()
    await #expect(throws: DaemonClientError.disconnected) { try await waiting.value }
    await #expect(throws: DaemonClientError.disconnected) { try await client.send(AddNote(text: "hi")) }
  }

  @Test(arguments: [RequestResult.commandAccepted(.init(result: "text", lastEvent: 7)), .turnCompleted])
  func unreadableResultFailsItsCommandOnly(result: RequestResult) async throws {
    let client = try await makeClient()
    let unreadable = Task { try await client.send(AddNote(text: "hi")) }
    try await socket.waitForSentCount(1)
    try socket.deliver(.reply(.init(id: firstID, result: result)))
    await #expect(throws: DaemonClientError.unexpectedReply) { try await unreadable.value }

    async let next = client.send(AddNote(text: "hi"))
    try await socket.waitForSentCount(2)
    try socket.deliver(accepted(id: secondID, result: ["id": 2]))
    #expect(try await next.result.id == 2)
  }

  @Test
  func subscriptionReportsStartThenStreamsEventsBesideOtherRequests() async throws {
    let client = try await makeClient()
    let subscription = try await subscribe(client, from: position)
    #expect(subscription.start == position)
    #expect(try socket.sentRequests() == [.subscribe(.init(id: firstID, position: position))])

    var events = subscription.makeAsyncIterator()
    try socket.deliver(.event(.init(id: firstID, event: event(8))))
    #expect(try await events.next() == event(8))
    async let status = client.status()
    try await socket.waitForSentCount(2)
    try socket.deliver(.reply(.init(id: secondID, result: .status(self.status(uptime: 1)))))
    #expect(try await status.uptime == 1)
    try socket.deliver(.event(.init(id: firstID, event: event(9))))
    #expect(try await events.next() == event(9))
  }

  @Test
  func droppingSubscriptionUnsubscribes() async throws {
    let client = try await makeClient()
    var subscription: EventSubscription? = try await subscribe(client)
    #expect(subscription?.start == position)
    subscription = nil
    try await socket.waitForSentCount(2)
    #expect(try socket.sentRequests() == [.subscribe(.init(id: firstID, position: nil)), .unsubscribe(.init(id: firstID))])
  }

  @Test
  func cancellingReaderOfEventsUnsubscribes() async throws {
    let client = try await makeClient()
    let subscription = try await subscribe(client)
    let reading = Task { for try await _ in subscription {} }
    reading.cancel()
    try await reading.value
    try await socket.waitForSentCount(2)
    #expect(try socket.sentRequests().last == .unsubscribe(.init(id: firstID)))
  }

  @Test
  func cancellingUnansweredSubscriptionUnsubscribes() async throws {
    let client = try await makeClient()
    let subscribing = Task { try await client.subscribe() }
    try await socket.waitForSentCount(1)
    subscribing.cancel()
    await #expect(throws: CancellationError.self) { try await subscribing.value }
    try await socket.waitForSentCount(2)
    #expect(try socket.sentRequests().last == .unsubscribe(.init(id: firstID)))
  }

  @Test
  func droppedConnectionEndsSubscriptionWithErrorAfterItsEvents() async throws {
    let client = try await makeClient()
    var events = try await subscribe(client).makeAsyncIterator()
    try socket.deliver(.event(.init(id: firstID, event: event(8))))
    socket.close()
    #expect(try await events.next() == event(8))
    await #expect(throws: DaemonClientError.disconnected) { try await events.next() }
    await #expect(throws: DaemonClientError.disconnected) { try await client.subscribe() }
  }

  @Test
  func failedSubscriptionThrowsWithoutUnsubscribing() async throws {
    let client = try await makeClient()
    var events = try await subscribe(client).makeAsyncIterator()
    try socket.deliver(.error(.init(id: firstID, code: .subscriptionFailed, message: "No")))
    await #expect(throws: DaemonClientError.refused(code: .subscriptionFailed, message: "No")) { try await events.next() }

    async let status = client.status()
    try await socket.waitForSentCount(2)
    try socket.deliver(.reply(.init(id: secondID, result: .status(self.status(uptime: 1)))))
    #expect(try await status.uptime == 1)
    #expect(try socket.sentRequests().last == .query(.init(id: secondID, query: .status)))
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

  private let position = LogPosition(logID: "log", sequence: 7)

  private func event(_ sequence: Int) -> LoggedEvent {
    LoggedEvent(sequence: sequence, name: "note.added", payload: "{}")
  }

  /// Opens the first subscription, and answers it with `position`.
  private func subscribe(_ client: DaemonClient, from sent: LogPosition? = nil) async throws -> EventSubscription {
    async let subscription = client.subscribe(from: sent)
    try await socket.waitForSentCount(1)
    try socket.deliver(.subscribed(.init(id: firstID, start: position)))
    return try await subscription
  }

  private func addNoteRequest(id: String) -> ClientRequest {
    .command(.init(id: id, command: .featureCommand(.init(name: "note.add", content: ["text": "hi"]))))
  }

  private func accepted(id: String, result: JSONValue, lastEvent: Int? = nil) -> ClientReply {
    .reply(.init(id: id, result: .commandAccepted(.init(result: result, lastEvent: lastEvent))))
  }

  private func status(uptime: Int) -> DaemonStatus {
    DaemonStatus(version: "0.1.0", pid: 1, uptime: uptime, clients: 1, hosts: 0)
  }
}

private struct AddNote: DaemonCommand {
  static let name = "note.add"
  var text: String

  struct Result: Codable, Hashable {
    var id: Int
  }
}

private final class FakeSocket: DaemonSocket {
  private let incoming = AsyncThrowingStream<String, any Error>.makeStream()
  private let sent = Mutex<[String]>([])

  func send(_ text: String) async throws {
    sent.withLock { $0.append(text) }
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

  func sentRequests() throws -> [ClientRequest] {
    try sent.withLock { $0 }.map { try JSONDecoder().decode(ClientRequest.self, from: Data($0.utf8)) }
  }

  func waitForSentCount(_ count: Int) async throws {
    while sent.withLock({ $0.count }) < count {
      try await Task.sleep(for: .milliseconds(1))
    }
  }
}
