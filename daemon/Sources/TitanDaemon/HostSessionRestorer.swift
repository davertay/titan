import DaemonStore

/// Brings back the sessions whose hosts outlived the last daemon.
struct HostSessionRestorer {
  let sessions: HostSessionFactory
  let store: HostMessageStore

  /// Accepts the hosts' tokens from now on. Call `waitForReturn` on each session once the daemon runs.
  func restore() throws -> [HostSession] {
    try store.loadSessions().map(sessions.restore)
  }
}
