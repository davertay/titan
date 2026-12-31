import Synchronization

final class ConnectionCounter: ConnectionCounting {
  private let counts = Mutex<[Peer: Int]>([:])

  func opened(_ peer: Peer) {
    counts.withLock { $0[peer, default: 0] += 1 }
  }

  func closed(_ peer: Peer) {
    counts.withLock { $0[peer, default: 0] -= 1 }
  }

  func count(of peer: Peer) -> Int {
    counts.withLock { $0[peer, default: 0] }
  }
}
