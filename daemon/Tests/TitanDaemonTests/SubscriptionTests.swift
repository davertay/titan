import ClientProtocol
import CustomDump
import DaemonClient
import DaemonEvents
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import DaemonStore
@testable import TitanDaemon

/// The clock never moves, so a daemon that waits for a subscription to be answered never stops.
@Suite(
  .dependencies {
    $0.continuousClock = TestClock()
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
final class SubscriptionTests {
  private let file = DatabaseFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/daemon.sqlite"))

  deinit {
    try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
  }

  @Test
  func catchesUpThenFollowsWhileOtherRequestsAreAnswered() async throws {
    try await withDaemonAndDatabase(file: file) { port, database in
      try await append(["1", "2"], to: database)
      let client = try await connect(port)
      let subscription = try await client.subscribe()
      #expect(subscription.start.sequence == 0)
      var events = subscription.makeAsyncIterator()
      #expect(try await events.next() == LoggedEvent(sequence: 1, name: "test.noted", payload: #"{"text":"1"}"#))
      #expect(try await events.next()?.sequence == 2)
      #expect(try await client.status().clients == 1)
      try await append(["3"], to: database)
      #expect(try await events.next()?.payload == #"{"text":"3"}"#)
      #expect(try await client.status().clients == 1)
    }
  }

  @Test
  func continuesAfterRestartButStartsOverWithRecreatedDatabase() async throws {
    let original = try await withDaemonAndDatabase(file: file) { port, database in
      try await append(["1", "2"], to: database)
      return try await connect(port).subscribe().start
    }
    let position = LogPosition(logID: original.logID, sequence: 1)
    try await withDaemonAndDatabase(file: file) { port, _ in
      let subscription = try await connect(port).subscribe(from: position)
      #expect(subscription.start == position)
      #expect(try await subscription.first { _ in true }?.sequence == 2)
    }
    try FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
    try await withDaemonAndDatabase(file: file) { port, database in
      try await append(["new"], to: database)
      let subscription = try await connect(port).subscribe(from: position)
      #expect(subscription.start.logID != original.logID)
      #expect(subscription.start.sequence == 0)
      #expect(try await subscription.first { _ in true }?.payload == #"{"text":"new"}"#)
    }
  }

  @Test
  func deliversLargestPayload() async throws {
    let envelope = try JSONEncoder().encode(Noted(text: "")).count
    // A slash is two bytes in the payload, and four in the message that holds it.
    let text = String(repeating: "/", count: (EventLog.maxPayloadSize - envelope) / 2)
    try await withDaemonAndDatabase(file: file) { port, database in
      try await append([text], to: database)
      let event = try #require(try await connect(port).subscribe().first { _ in true })
      #expect(event.payload.utf8.count > EventLog.maxPayloadSize - 2)
      #expect(try JSONDecoder().decode(Noted.self, from: Data(event.payload.utf8)).text == text)
    }
  }

  @Test
  func droppingStreamEndsOnlyItsSubscription() async throws {
    try await withDaemonAndDatabase(file: file) { port, database in
      let client = try await connect(port)
      let kept = try await client.subscribe()
      var dropped: EventSubscription? = try await client.subscribe()
      #expect(dropped?.start == kept.start)
      #expect(database.logGrowth.listenerCount == 2)
      dropped = nil
      try await waitForListeners(1, in: database)
      try await append(["1"], to: database)
      #expect(try await kept.first { _ in true }?.sequence == 1)
    }
  }

  @Test
  func losingConnectionEndsSubscription() async throws {
    try await withDaemonAndDatabase(file: file) { port, database in
      let connection = try silentWebSocket(path: "/client", port: port, token: "correct-token")
      sendMessage(#"{"type":"subscribe","id":"s1"}"#, on: connection)
      try await waitForListeners(1, in: database)
      close(connection)
      try await waitForListeners(0, in: database)
    }
  }

  @Test
  func subscriberThatStopsReadingHoldsUpNothing() async throws {
    try await withDaemonAndDatabase(file: file) { port, database in
      let text = String(repeating: "a", count: 60_000)
      let count = 200
      try await append(Array(repeating: text, count: count), to: database)
      let connection = try silentWebSocket(path: "/client", port: port, token: "correct-token")
      defer { close(connection) }
      sendMessage(#"{"type":"subscribe","id":"s1"}"#, on: connection)
      var buffer = [UInt8](repeating: 0, count: 1 << 16)
      #expect(recv(connection, &buffer, buffer.count, 0) > 0)
      // Time enough for a daemon that doesn't wait for the subscriber to read the whole log.
      try await Task.sleep(for: .milliseconds(500))

      try await append(["another"], to: database)
      #expect(try await connect(port).status().clients == 2)
      try await database.writer.write { db in
        try EventRecord.find(count).update { $0.payload = "changed" }.execute(db)
      }
      var tail = ""
      while !tail.contains("another") {
        let received = recv(connection, &buffer, buffer.count, 0)
        try #require(received > 0)
        tail = String(tail.suffix(1000)) + String(decoding: buffer.prefix(received), as: UTF8.self)
        if tail.contains("changed") { return }
      }
      Issue.record("The daemon read the end of the log before the subscriber was ready for it.")
    }
  }

  @Test
  func shutdownEndsSubscriptionsWithoutWaiting() async throws {
    let clock = ContinuousClock()
    let (subscription, start) = try await withDaemonAndDatabase(file: file) { port, database in
      try await append(Array(repeating: String(repeating: "a", count: 60_000), count: 200), to: database)
      return (try await connect(port).subscribe(), clock.now)
    }
    #expect(clock.now - start < .seconds(3))
    await #expect(throws: DaemonClientError.disconnected) {
      for try await _ in subscription {}
    }
  }

  @Test
  func unreadableLogFailsOnlyTheSubscription() async throws {
    let log = LogRecorder()
    try await withDaemonAndDatabase(file: file, logger: log.logger) { port, database in
      try await database.writer.write { try $0.execute(sql: "DROP TABLE events") }
      let client = try await connect(port)
      let error = await #expect(throws: DaemonClientError.self) { try await client.subscribe() }
      guard case .refused(.subscriptionFailed, _) = error else {
        Issue.record("Unexpected error: \(String(describing: error))")
        return
      }
      #expect(try await client.status().clients == 1)
    }
    #expect(log.warnings.contains { $0.contains("A subscription failed") && $0.contains("no such table") })
  }

  @Test
  func refusesIDOfOpenSubscription() async throws {
    try await withDaemonAndDatabase(file: file) { port, database in
      let client = URLSession.shared.webSocketTask(with: request(path: "/client", port: port, authorization: "Bearer correct-token"))
      client.resume()
      defer { client.cancel(with: .normalClosure, reason: nil) }
      let subscribe = #"{"type":"subscribe","id":"s1"}"#
      try await client.send(.string(subscribe))
      guard case .subscribed = try await client.receiveReply() else {
        Issue.record("Expected the subscription to start")
        return
      }
      try await client.send(.string(subscribe))
      guard case .error(let failure) = try await client.receiveReply() else {
        Issue.record("Expected an error")
        return
      }
      #expect(failure.id == "s1")
      #expect(failure.code == .invalid)
      #expect(database.logGrowth.listenerCount == 1)
    }
  }

  private func connect(_ port: Int) async throws -> DaemonClient {
    try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
  }

  private func append(_ texts: [String], to database: DaemonDatabase) async throws {
    try await EventLog(database: database, types: [Noted.self])
      .write { transaction in
        for text in texts { try transaction.append(Noted(text: text)) }
      }
  }

  /// Runs until the suite's time limit if the count never matches.
  private func waitForListeners(_ count: Int, in database: DaemonDatabase) async throws {
    while database.logGrowth.listenerCount != count {
      try await Task.sleep(for: .milliseconds(5))
    }
  }
}

extension URLSessionWebSocketTask {
  fileprivate func receiveReply() async throws -> ClientReply {
    guard case .string(let text) = try await receive() else { throw URLError(.cannotParseResponse) }
    return try JSONDecoder().decode(ClientReply.self, from: Data(text.utf8))
  }
}

private struct Noted: DaemonEvent {
  static let name = "test.noted"
  var text: String

  func apply(to db: Database) throws {}
}
