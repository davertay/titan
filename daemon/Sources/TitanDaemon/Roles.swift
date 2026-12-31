import ClientProtocol

/// Decides whether a token gives access as a client.
protocol ClientAuthorizing: Sendable {
  func isAuthorized(_ token: String) -> Bool
}

/// Reports what the daemon is and how long it has been running.
protocol StatusReporting: Sendable {
  func status() -> DaemonStatus
}
