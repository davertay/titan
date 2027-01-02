import Dependencies
import DependenciesTestSupport
import Testing

@testable import DaemonSync

/// Returns once the condition holds. As with every wait in the sync tests, only the suite's time limit ends it if that never happens.
func poll(until condition: () async throws -> Bool) async throws {
  while try await !condition() { try await Task.sleep(for: .milliseconds(1)) }
}

/// Advances the clock in small steps, because a command in progress has its time limit on the same clock.
func waitUntilConnected(_ client: SyncClient, advancing clock: TestClock<Duration>) async throws {
  try await poll {
    if client.state.connection == .connected { return true }
    await clock.advance(by: .milliseconds(50))
    return false
  }
}
