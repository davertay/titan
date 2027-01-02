import DaemonStore
import Dependencies
import Logging

/// Makes sessions whose hosts can connect with their token until the session ends.
struct HostSessionFactory {
  private let tokens: any HostTokenStoring
  private let store: any HostMessageSaving
  private let logger: Logger
  @Dependency(\.suspendingClock)
  private var clock
  @Dependency(\.uuid)
  private var uuid

  init(tokens: any HostTokenStoring, store: any HostMessageSaving, logger: Logger) {
    self.tokens = tokens
    self.store = store
    self.logger = logger
  }

  func create(id: String, tokenHash: HostTokenHash) -> HostSession {
    acceptingToken(tokenHash) { onEnd in
      HostSession(id: id, tokenHash: tokenHash, store: store, clock: clock, uuid: uuid, logger: logger, onEnd: onEnd)
    }
  }

  func restore(_ saved: SavedHostSession) -> HostSession {
    acceptingToken(saved.tokenHash) { onEnd in
      HostSession(restoring: saved, store: store, clock: clock, uuid: uuid, logger: logger, onEnd: onEnd)
    }
  }

  private func acceptingToken(_ hash: HostTokenHash, makeSession: (_ onEnd: @escaping @Sendable () -> Void) -> HostSession) -> HostSession {
    let session = makeSession { [tokens] in tokens.revoke(hash) }
    tokens.add(hash, for: session)
    return session
  }
}
