import ClientProtocol
import Foundation
import Synchronization

@testable import DaemonClient

/// A daemon in memory. It answers subscriptions from its log and status queries, and refuses connections while it has a failure.
/// Commands get no answer unless the test gives it one.
final class FakeDaemon: Sendable {
  private struct Storage {
    var failure: DaemonClientError?
    var token = ClientToken(rawValue: "secret-token")!
    var log: [LoggedEvent] = []
    var sockets: [FakeSocket] = []
    var attempts = 0
    var subscriptions: [LogPosition?] = []
    var lastSubscriptionID: String?
    var commands: [ClientRequest.Command] = []
    var commandAnswer: (@Sendable (ClientRequest.Command) -> ClientReply)?
  }

  private let storage = Mutex(Storage())

  var attempts: Int { storage.withLock { $0.attempts } }
  /// The position that each subscription asked for.
  var subscriptions: [LogPosition?] { storage.withLock { $0.subscriptions } }
  /// Every command that arrived, including repeats.
  var commands: [ClientRequest.Command] { storage.withLock { $0.commands } }
  var openConnections: Int { storage.withLock { $0.sockets.count { !$0.isClosed } } }

  func setFailure(_ failure: DaemonClientError?) {
    storage.withLock { $0.failure = failure }
  }

  /// Replaces the log without sending anything to clients that are already subscribed.
  func setLog(_ log: [LoggedEvent]) {
    storage.withLock { $0.log = log }
  }

  /// Adds to the log, and sends the event to the client that subscribed last.
  func append(_ event: LoggedEvent) throws {
    let subscriptionID = storage.withLock { storage in
      storage.log.append(event)
      return storage.lastSubscriptionID
    }
    if let subscriptionID { try send(.event(.init(id: subscriptionID, event: event))) }
  }

  func answerCommands(_ answer: @escaping @Sendable (ClientRequest.Command) -> ClientReply) {
    storage.withLock { $0.commandAnswer = answer }
  }

  /// Returns once that many commands have arrived. Runs until the suite's time limit if they never do.
  func waitForCommands(_ count: Int) async throws {
    while commands.count < count { try await Task.sleep(for: .milliseconds(1)) }
  }

  func send(_ reply: ClientReply) throws {
    for socket in storage.withLock({ $0.sockets }) { try socket.deliver(reply) }
  }

  func dropConnections() {
    storage.withLock { $0.sockets }.forEach { $0.close() }
  }

  func makeConnection(tokenFile: ClientTokenFile? = nil) async throws -> DaemonClient {
    let settings =
      try tokenFile.map { try ConnectionSettings.forClient(environment: [:], tokenFile: $0) }
      ?? ConnectionSettings(token: ClientToken(rawValue: "secret-token")!)
    return try await DaemonClient(settings: settings) { try self.connect($0) }
  }

  func connect(_ settings: ConnectionSettings) throws -> any DaemonSocket {
    try storage.withLock { storage in
      storage.attempts += 1
      if let failure = storage.failure { throw failure }
      guard settings.token == storage.token else { throw DaemonClientError.tokenRefused }
      let socket = FakeSocket { [weak self] in self?.answer($0) ?? [] }
      storage.sockets.append(socket)
      return socket
    }
  }

  private func answer(_ request: ClientRequest) -> [ClientReply] {
    if case .query(let query) = request, query.query == .status {
      let status = DaemonStatus(version: "1", pid: 1, uptime: 1, clients: 1, hosts: 0)
      return [.reply(.init(id: query.id, result: .status(status)))]
    }
    if case .command(let command) = request {
      let answer = storage.withLock { storage in
        storage.commands.append(command)
        return storage.commandAnswer
      }
      return answer.map { [$0(command)] } ?? []
    }
    guard case .subscribe(let subscribe) = request else { return [] }
    return storage.withLock { storage in
      storage.subscriptions.append(subscribe.position)
      storage.lastSubscriptionID = subscribe.id
      let start = subscribe.position ?? LogPosition(logID: "log", sequence: 0)
      let events = storage.log.filter { $0.sequence > start.sequence }
      return [.subscribed(.init(id: subscribe.id, start: start))] + events.map { .event(.init(id: subscribe.id, event: $0)) }
    }
  }
}

final class FakeSocket: DaemonSocket {
  private let incoming = AsyncThrowingStream<String, any Error>.makeStream()
  private let closed = Mutex(false)
  private let answer: @Sendable (ClientRequest) -> [ClientReply]

  init(answer: @escaping @Sendable (ClientRequest) -> [ClientReply]) {
    self.answer = answer
  }

  var isClosed: Bool { closed.withLock { $0 } }

  func send(_ text: String) async throws {
    guard !isClosed else { throw URLError(.networkConnectionLost) }
    for reply in answer(try JSONDecoder().decode(ClientRequest.self, from: Data(text.utf8))) { try deliver(reply) }
  }

  func deliver(_ reply: ClientReply) throws {
    incoming.continuation.yield(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
  }

  func receive() async throws -> String {
    for try await text in incoming.stream { return text }
    throw URLError(.networkConnectionLost)
  }

  func close() {
    closed.withLock { $0 = true }
    incoming.continuation.finish()
  }
}
