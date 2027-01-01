import ClientProtocol
import Foundation
import Synchronization

@testable import DaemonClient

/// A daemon in memory. It answers subscriptions from its log and status queries, and refuses connections while it has a failure.
final class FakeDaemon: Sendable {
  private struct Storage {
    var failure: DaemonClientError?
    var token = ClientToken(rawValue: "secret-token")!
    var log: [LoggedEvent] = []
    var sockets: [FakeSocket] = []
    var attempts = 0
    var subscriptions: [LogPosition?] = []
  }

  private let storage = Mutex(Storage())

  var attempts: Int { storage.withLock { $0.attempts } }
  /// The position that each subscription asked for.
  var subscriptions: [LogPosition?] { storage.withLock { $0.subscriptions } }
  var openConnections: Int { storage.withLock { $0.sockets.count { !$0.isClosed } } }

  func setFailure(_ failure: DaemonClientError?) {
    storage.withLock { $0.failure = failure }
  }

  /// Replaces the log without sending anything to clients that are already subscribed.
  func setLog(_ log: [LoggedEvent]) {
    storage.withLock { $0.log = log }
  }

  func dropConnections() {
    storage.withLock { $0.sockets }.forEach { $0.close() }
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
    guard case .subscribe(let subscribe) = request else { return [] }
    return storage.withLock { storage in
      storage.subscriptions.append(subscribe.position)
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
    for reply in answer(try JSONDecoder().decode(ClientRequest.self, from: Data(text.utf8))) {
      incoming.continuation.yield(String(decoding: try JSONEncoder().encode(reply), as: UTF8.self))
    }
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
