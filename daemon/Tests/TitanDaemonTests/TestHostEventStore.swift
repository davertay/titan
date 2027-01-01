import HostProtocol
import Synchronization

@testable import TitanDaemon

/// Keeps each batch in memory.
final class TestHostEventStore: HostEventSaving {
  private let saved = Mutex<[[HostMessage.Event]]>([])
  private let commit: @Sendable () async throws -> Void

  /// - Parameter commit: Runs before each batch is kept. Throw to fail the save.
  init(commit: @escaping @Sendable () async throws -> Void = {}) {
    self.commit = commit
  }

  /// The `seq` of each saved event, by batch.
  var batches: [[Int]] { saved.withLock { $0.map { $0.map(\.seq) } } }

  func save(_ events: [HostMessage.Event], sessionID: String) async throws {
    try await commit()
    saved.withLock { $0.append(events) }
  }
}
