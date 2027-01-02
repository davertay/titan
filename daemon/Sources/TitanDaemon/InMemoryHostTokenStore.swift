import DaemonStore
import Synchronization

final class InMemoryHostTokenStore: HostTokenStoring {
  private let sessions = Mutex<[HostTokenHash: HostSession]>([:])

  func add(_ hash: HostTokenHash, for session: HostSession) {
    sessions.withLock { $0[hash] = session }
  }

  func revoke(_ hash: HostTokenHash) {
    sessions.withLock { $0[hash] = nil }
  }

  func session(for token: HostToken) -> HostSession? {
    sessions.withLock { $0[HostTokenHash(of: token)] }
  }
}
