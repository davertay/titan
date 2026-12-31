import Synchronization

final class InMemoryHostTokenStore: HostTokenStoring {
  private let tokens = Mutex<Set<HostToken>>([])

  func add(_ token: HostToken) {
    tokens.withLock { _ = $0.insert(token) }
  }

  func isAuthorized(_ token: String) -> Bool {
    tokens.withLock { $0 }.contains { $0.matches(token) }
  }
}
