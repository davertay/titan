import ClientProtocol

enum Peer: Hashable, Sendable {
  case client
  case host
}

protocol ClientAuthorizing: Sendable {
  func isAuthorized(_ token: String) -> Bool
}

/// Tokens can be added and revoked while the daemon runs.
protocol HostTokenStoring: Sendable {
  func add(_ token: HostToken, for session: HostSession)
  func revoke(_ token: HostToken)
  /// Returns `nil` if the token is unknown or revoked.
  func session(for token: HostToken) -> HostSession?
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
