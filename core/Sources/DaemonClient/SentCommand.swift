import ClientProtocol
import DaemonEvents

/// A feature's command that is waiting for its answer.
package struct SentCommand<Command: DaemonCommand>: Sendable {
  let responses: AsyncThrowingStream<DaemonClient.Response, any Error>

  package func accepted() async throws -> CommandAccepted<Command.Result> {
    guard case .commandAccepted(let accepted) = try await DaemonClient.result(of: responses),
      let result = try? accepted.result.decoded(as: Command.Result.self)
    else { throw DaemonClientError.unexpectedReply }
    return CommandAccepted(result: result, lastEvent: accepted.lastEvent)
  }
}
