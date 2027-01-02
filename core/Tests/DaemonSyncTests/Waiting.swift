import DaemonSync
import Testing

/// Returns once the condition holds. As with every wait in these tests, only the suite's time limit ends it if that never happens.
func poll(until condition: () async throws -> Bool) async throws {
  while try await !condition() { try await Task.sleep(for: .milliseconds(1)) }
}

func wait(for connection: ConnectionState, in client: SyncClient) async throws {
  try await waitForState(of: client) { $0.connection == connection }
}

func waitForUnappliedEvent(in client: SyncClient) async throws {
  try await waitForState(of: client) { $0.unappliedEvent != nil }
}

private func waitForState(of client: SyncClient, where matches: (SyncState) -> Bool) async throws {
  for await state in client.states where matches(state) { return }
  Issue.record("The client stopped as \(client.state)")
}
