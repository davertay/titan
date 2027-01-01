import Dependencies
import ServiceLifecycle

/// Holds up shutdown until clients have the final messages of their requests. Subscriptions have none, so they don't count.
/// It waits only for a limited time, because a client that stopped reading never gets them.
actor UnansweredRequests: Service {
  static let waitLimit = Duration.seconds(3)

  private var count = 0
  private var waiter: CheckedContinuation<Void, Never>?
  @Dependency(\.continuousClock)
  private var clock

  /// `work` must return only once it has sent the final message, or can't send it.
  func answer(_ work: @Sendable () async -> Void) async {
    count += 1
    await work()
    count -= 1
    if count == 0 { stopWaiting() }
  }

  func run() async {
    do { try await gracefulShutdown() } catch { return }
    if count == 0 { return }
    let limit = clock.after(Self.waitLimit) { await self.stopWaiting() }
    await withCheckedContinuation { waiter = $0 }
    limit.cancel()
  }

  private func stopWaiting() {
    waiter?.resume()
    waiter = nil
  }
}
