import Synchronization

/// Wakes whoever is following the event log after a commit adds to it.
final class LogGrowth: Sendable {
  private struct State {
    var listeners: [Int: AsyncStream<Void>.Continuation] = [:]
    var nextID = 0
  }

  private let state = Mutex(State())

  var listenerCount: Int { state.withLock { $0.listeners.count } }

  /// Signals that come while the listener is busy are merged into one.
  func signals() -> AsyncStream<Void> {
    let (signals, continuation) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      defer { state.nextID += 1 }
      state.listeners[state.nextID] = continuation
      return state.nextID
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { _ = $0.listeners.removeValue(forKey: id) }
    }
    return signals
  }

  func signal() {
    for listener in state.withLock({ Array($0.listeners.values) }) { listener.yield() }
  }
}
