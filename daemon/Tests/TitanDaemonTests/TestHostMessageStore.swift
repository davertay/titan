import DaemonStore
import HostProtocol
import Synchronization

@testable import TitanDaemon

/// Keeps sessions, commands and each batch of events in memory.
final class TestHostMessageStore: HostMessageSaving {
  private let saved = Mutex<[[HostMessage.Event]]>([])
  private let savedCommands = Mutex<[DaemonMessage.Command]>([])
  private let savedSessions = Mutex<[String: HostTokenHash]>([:])
  private let commitSession: @Sendable () async throws -> Void
  private let commit: @Sendable () async throws -> Void
  private let commitCommand: @Sendable (HostCommand) async throws -> Void

  /// The closures run before each batch, command or session is kept. Throw to fail the save.
  init(
    commit: @escaping @Sendable () async throws -> Void = {},
    commitCommand: @escaping @Sendable (HostCommand) async throws -> Void = { _ in },
    commitSession: @escaping @Sendable () async throws -> Void = {}
  ) {
    self.commitSession = commitSession
    self.commitCommand = commitCommand
    self.commit = commit
  }

  /// The token hash of each session that hasn't been removed.
  var sessions: [String: HostTokenHash] { savedSessions.withLock { $0 } }

  /// Every command ever saved, finished or not.
  var commands: [DaemonMessage.Command] { savedCommands.withLock { $0 } }

  /// The `seq` of each saved event, by batch.
  var batches: [[Int]] { saved.withLock { $0.map { $0.map(\.seq) } } }

  func saveSession(id: String, tokenHash: HostTokenHash) async throws {
    try await commitSession()
    savedSessions.withLock { $0[id] = tokenHash }
  }

  func removeSession(id: String) async throws {
    savedSessions.withLock { $0[id] = nil }
  }

  func save(_ command: DaemonMessage.Command, sessionID: String) async throws {
    try await commitCommand(command.command)
    savedCommands.withLock { $0.append(command) }
  }

  func save(_ events: [HostMessage.Event], sessionID: String) async throws {
    try await commit()
    saved.withLock { $0.append(events) }
  }
}

/// Holds up a save until the test releases it. Call `hold()` from one of the store's closures.
///
/// Each release lets one save through, and each wait is for one save, so a gate can be used again.
struct CommitGate {
  private let holds = AsyncStream<Void>.makeStream()
  private let releases = AsyncStream<Void>.makeStream()

  func hold() async {
    holds.continuation.yield()
    _ = await releases.stream.first { _ in true }
  }

  func waitUntilHeld() async {
    _ = await holds.stream.first { _ in true }
  }

  func release() {
    releases.continuation.yield()
  }
}
