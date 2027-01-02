import Synchronization

/// Measures how long the other side of a connection has been silent.
final class SilenceTimer<TimerClock: Clock<Duration>>: Sendable {
  private let clock: TimerClock
  private let lastHeard: Mutex<TimerClock.Instant>

  init(clock: TimerClock) {
    self.clock = clock
    lastHeard = Mutex(clock.now)
  }

  func restart() {
    lastHeard.withLock { $0 = clock.now }
  }

  /// Returns once this much time has passed without a restart.
  func wait(for limit: Duration) async throws {
    while true {
      let deadline = lastHeard.withLock { $0 }.advanced(by: limit)
      if clock.now >= deadline { return }
      try await clock.sleep(until: deadline, tolerance: nil)
    }
  }
}
