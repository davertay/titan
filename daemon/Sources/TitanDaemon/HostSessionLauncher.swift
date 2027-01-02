import DaemonStore
import Dependencies
import Logging

/// Starts a host that dials back to the daemon and registers with these credentials.
protocol HostProvisioning: Sendable {
  /// Returns without waiting for the host to register. `Logger.current` carries the session ID.
  func launch(_ credentials: HostCredentials) async throws -> any RunningHost
}

struct HostCredentials: Hashable, Sendable {
  let sessionID: String
  let token: HostToken
}

struct HostSessionLauncher: AgentSessionLaunching {
  private let tokens: any HostTokenStoring
  private let store: any HostMessageSaving
  private let provisioner: any HostProvisioning
  private let logger: Logger
  @Dependency(\.suspendingClock)
  private var clock
  @Dependency(\.uuid)
  private var uuid

  init(tokens: any HostTokenStoring, store: any HostMessageSaving, provisioner: any HostProvisioning, logger: Logger) {
    self.tokens = tokens
    self.store = store
    self.provisioner = provisioner
    self.logger = logger
  }

  /// Cancelling ends the session, and then returns only once the host is gone.
  func start(onCreate: @Sendable (any AgentSession) async throws -> Void) async throws -> any AgentSession {
    let credentials = HostCredentials(sessionID: uuid().uuidString, token: .random())
    let tokenHash = HostTokenHash(of: credentials.token)
    let session = HostSession(id: credentials.sessionID, tokenHash: tokenHash, store: store, clock: clock, uuid: uuid, logger: logger) { [tokens] in
      tokens.revoke(tokenHash)
    }
    tokens.add(tokenHash, for: session)
    do {
      try await onCreate(session)
      try await withLogger(session.logger) { _ in
        try await session.start { [provisioner] in try await provisioner.launch(credentials) }
      }
    } catch let error as CancellationError {
      await session.end(reason: "The start was cancelled.")
      await session.waitUntilEnded()
      throw error
    } catch {
      await session.end(reason: error.localizedDescription)
      throw error
    }
    return session
  }
}
