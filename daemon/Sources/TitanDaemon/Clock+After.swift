extension Clock where Duration == Swift.Duration {
  /// Measures the delay from this call, however late the task gets to run. Cancelling the task may be too late to stop `action`.
  func after(_ delay: Duration, _ action: @escaping @Sendable () async -> Void) -> Task<Void, any Error> {
    let deadline = now.advanced(by: delay)
    return Task {
      try await sleep(until: deadline, tolerance: nil)
      await action()
    }
  }
}
