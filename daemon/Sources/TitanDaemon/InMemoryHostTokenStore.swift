import Synchronization

final class InMemoryHostTokenStore: HostTokenStoring {
  private let sessions = Mutex<[HostToken: HostSession]>([:])

  func add(_ token: HostToken, for session: HostSession) {
    sessions.withLock { $0[token] = session }
  }

  func revoke(_ token: HostToken) {
    sessions.withLock { $0[token] = nil }
  }

  func session(for token: HostToken) -> HostSession? {
    sessions.withLock { $0 }.first { $0.key.matches(token.rawValue) }?.value
  }
}
