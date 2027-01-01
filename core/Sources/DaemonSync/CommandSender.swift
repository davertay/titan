import ClientProtocol
import DaemonClient
import DaemonEvents
import Foundation

/// Sends one command on each new connection, with the same ID, until the daemon answers it. Then waits for its events.
struct CommandSender: Sendable {
  static let timeLimit = Duration.seconds(20)

  let connection: ObservedValue<OpenConnection?>
  let lastCopiedEvent: ObservedValue<Int>
  let clock: any Clock<Duration>

  func send<Command: DaemonCommand>(_ command: Command, id: UUID) async throws -> CommandAccepted<Command.Result> {
    try await withThrowingTaskGroup(of: CommandAccepted<Command.Result>?.self) { group in
      group.addTask {
        let accepted = try await sendUntilAnswered(command, id: id)
        if let lastEvent = accepted.lastEvent { await waitUntilCopied(lastEvent) }
        return accepted
      }
      group.addTask {
        try? await clock.sleep(for: Self.timeLimit)
        return nil
      }
      defer { group.cancelAll() }
      do {
        while let finished = try await group.next() {
          if let accepted = finished { return accepted }
          // Only the sending task knows whether the command was sent or accepted, so let it end with the result or error.
          group.cancelAll()
        }
      } catch let error as CommandError {
        try Task.checkCancellation()
        throw error
      }
      throw CancellationError()
    }
  }

  /// Returns early if it is cancelled or syncing stops.
  private func waitUntilCopied(_ event: Int) async {
    for await last in lastCopiedEvent.values() where last >= event { return }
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
