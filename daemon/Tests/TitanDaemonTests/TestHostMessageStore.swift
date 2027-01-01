import HostProtocol
import Synchronization

@testable import TitanDaemon

/// Keeps commands and each batch of events in memory.
final class TestHostMessageStore: HostMessageSaving {
  private let saved = Mutex<[[HostMessage.Event]]>([])
  private let savedCommands = Mutex<[DaemonMessage.Command]>([])
  private let commit: @Sendable () async throws -> Void
  private let commitCommand: @Sendable (HostCommand) async throws -> Void

  /// - Parameters:
  ///   - commit: Runs before each batch is kept. Throw to fail the save.
  ///   - commitCommand: Runs before each command is kept. Throw to fail the save.
  init(
    commit: @escaping @Sendable () async throws -> Void = {},
    commitCommand: @escaping @Sendable (HostCommand) async throws -> Void = { _ in }
  ) {
    self.commitCommand = commitCommand
    self.commit = commit
  }

  /// Every command ever saved, finished or not.
  var commands: [DaemonMessage.Command] { savedCommands.withLock { $0 } }

  /// The `seq` of each saved event, by batch.
  var batches: [[Int]] { saved.withLock { $0.map { $0.map(\.seq) } } }

  func save(_ command: DaemonMessage.Command, sessionID: String) async throws {
    try await commitCommand(command.command)
    savedCommands.withLock { $0.append(command) }
  }

  func save(_ events: [HostMessage.Event], sessionID: String) async throws {
    try await commit()
    saved.withLock { $0.append(events) }
  }
}
