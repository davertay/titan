import DaemonStore
import Dependencies
import Logging

/// Brings back the sessions whose hosts outlived the last daemon.
struct HostSessionRestorer {
  private let tokens: any HostTokenStoring
  private let store: HostMessageStore
  private let logger: Logger
  @Dependency(\.suspendingClock)
  private var clock
  @Dependency(\.uuid)
  private var uuid

  init(tokens: any HostTokenStoring, store: HostMessageStore, logger: Logger) {
    self.tokens = tokens
    self.store = store
    self.logger = logger
  }

  /// Accepts the hosts' tokens from now on. Call `waitForReturn` on each session once the daemon runs.
  func restore() throws -> [HostSession] {
    try store.loadSessions()
      .map { saved in
        let session = HostSession(
          id: saved.id,
          tokenHash: saved.tokenHash,
          restoring: saved,
          store: store,
          clock: clock,
          uuid: uuid,
          logger: logger,
          onEnd: { [tokens] in tokens.revoke(saved.tokenHash) }
        )
        tokens.add(saved.tokenHash, for: session)
        return session
      }
  }
}
