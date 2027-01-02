/// Runs the operation, and cancels it if it takes longer than the limit or the caller is cancelled.
///
/// Always waits for the operation to end, and returns its own result or throws its own error.
func withTimeLimit<Value: Sendable>(
  _ limit: Duration,
  clock: any Clock<Duration>,
  operation: @escaping @Sendable () async throws -> Value
) async throws -> Value {
  let running = Task { try await operation() }
  async let _: Void = {
    try await clock.sleep(for: limit)
    running.cancel()
  }()
  return try await withTaskCancellationHandler {
    try await running.value
  } onCancel: {
    running.cancel()
  }
}
