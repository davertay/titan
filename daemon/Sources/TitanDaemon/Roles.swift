import ClientProtocol

/// What is on the other end of a connection.
enum Peer: Hashable, Sendable {
  case client
  case host
}

/// Decides whether a token gives access as a client.
protocol ClientAuthorizing: Sendable {
  func isAuthorized(_ token: String) -> Bool
}

/// Holds the tokens that give access as a host. Tokens can be added while the daemon runs.
protocol HostTokenStoring: Sendable {
  func add(_ token: HostToken)
  func isAuthorized(_ token: String) -> Bool
}

/// Counts open connections. Each `opened` must be followed by one `closed`.
protocol ConnectionCounting: Sendable {
  func opened(_ peer: Peer)
  func closed(_ peer: Peer)
  func count(of peer: Peer) -> Int
}

/// Reports what the daemon is, how long it has been running and what is connected to it.
protocol StatusReporting: Sendable {
  func status() -> DaemonStatus
}
