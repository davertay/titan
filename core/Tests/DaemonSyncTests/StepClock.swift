import Synchronization

/// Time stands still until the test ends a wait, so waits can be checked one by one.
final class StepClock: Clock {
  struct Instant: InstantProtocol {
    var offset = Duration.zero

    func advanced(by duration: Duration) -> Self { Self(offset: offset + duration) }
    func duration(to other: Self) -> Duration { other.offset - offset }
    static func < (lhs: Self, rhs: Self) -> Bool { lhs.offset < rhs.offset }
  }

  private let waits = Mutex<(started: [Duration], ended: Int)>(([], 0))

  var now: Instant { waits.withLock { Instant(offset: $0.started.prefix($0.ended).reduce(.zero, +)) } }
  var minimumResolution: Duration { .zero }

  func sleep(until deadline: Instant, tolerance: Duration?) async throws {
    let wait = now.duration(to: deadline)
    let count = waits.withLock { waits in
      waits.started.append(wait)
      return waits.started.count
    }
    while waits.withLock({ $0.ended < count }) { try await Task.sleep(for: .milliseconds(1)) }
  }

  /// Returns once something is waiting. Runs until the suite's time limit if nothing ever does.
  func waitForSleep() async throws {
    while waits.withLock({ $0.started.count == $0.ended }) { try await Task.sleep(for: .milliseconds(1)) }
  }

  /// Ends the next wait once it has started, and returns its length.
  @discardableResult
  func endWait() async throws -> Duration {
    try await waitForSleep()
    return waits.withLock { waits in
      waits.ended += 1
      return waits.started[waits.ended - 1]
    }
  }
}
