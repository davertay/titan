import ClientProtocol
import DaemonClient
import DaemonEvents
import Foundation

/// Sends one command on each new connection, with the same ID, until the daemon answers it.
struct CommandSender: Sendable {
  static let timeLimit = Duration.seconds(20)

  let connection: ObservedValue<OpenConnection?>
  let clock: any Clock<Duration>

  func send<Command: DaemonCommand>(_ command: Command, id: UUID) async throws -> CommandAccepted<Command.Result> {
    try await withThrowingTaskGroup(of: CommandAccepted<Command.Result>?.self) { group in
      group.addTask { try await sendUntilAnswered(command, id: id) }
      group.addTask {
        try? await clock.sleep(for: Self.timeLimit)
        return nil
      }
      defer { group.cancelAll() }
      do {
        while let finished = try await group.next() {
          if let accepted = finished { return accepted }
          // Only the sending task knows whether the command was sent, so let it end with the error.
          group.cancelAll()
        }
      } catch let error as CommandError {
        try Task.checkCancellation()
        throw error
      }
      throw CancellationError()
    }
  }

  /// Throws a `CommandError` if it is cancelled, or the client stops, before there is an answer.
  private func sendUntilAnswered<Command: DaemonCommand>(_ command: Command, id: UUID) async throws -> CommandAccepted<Command.Result> {
    var wasSent = false
    for await connection in connection.values() {
      if Task.isCancelled { break }
      guard let sent = try await connection?.client.startIfOpen(command, id: id) else { continue }
      wasSent = true
      do {
        return try await sent.accepted()
      } catch DaemonClientError.disconnected {
        continue
      } catch is CancellationError {
        break
      }
    }
    throw wasSent ? CommandError.outcomeUnknown : .neverSent
  }
}
