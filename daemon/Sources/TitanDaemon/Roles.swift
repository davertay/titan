import ClientProtocol

enum Peer: Hashable, Sendable {
  case client
  case host
}

protocol ClientAuthorizing: Sendable {
  func isAuthorized(_ token: String) -> Bool
}

/// Tokens can be added while the daemon runs.
protocol HostTokenStoring: Sendable {
  func add(_ token: HostToken)
  func isAuthorized(_ token: String) -> Bool
}

/// Each `opened` must be followed by one `closed`.
protocol ConnectionCounting: Sendable {
  func opened(_ peer: Peer)
  func closed(_ peer: Peer)
  func count(of peer: Peer) -> Int
}

protocol StatusReporting: Sendable {
  func status() -> DaemonStatus
}
