import ClientProtocol

/// Every event after a position in the daemon's log, once and in order: first those already saved, then each new one.
///
/// Throws if the connection ends. Dropping the subscription, or cancelling the task that reads it, ends it in the daemon too.
/// It keeps the connection open, and events that arrive faster than they are read wait in memory.
public struct EventSubscription: AsyncSequence, Sendable {
  /// Where the events start. If this isn't the position that was asked for, the caller's copy is from another history of events
  /// and must be wiped.
  public let start: LogPosition
  let responses: AsyncThrowingStream<DaemonClient.Response, any Error>

  public func makeAsyncIterator() -> AsyncIterator {
    AsyncIterator(responses: responses.makeAsyncIterator())
  }

  public struct AsyncIterator: AsyncIteratorProtocol {
    var responses: AsyncThrowingStream<DaemonClient.Response, any Error>.AsyncIterator

    public mutating func next() async throws -> LoggedEvent? {
      switch try await responses.next() {
      case .event(let event): event
      case nil: nil
      case .update, .result, .subscribed: throw DaemonClientError.unexpectedReply
      }
    }
  }
}
