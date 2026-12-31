import Dependencies
import Logging

/// Starts a host that dials back to the daemon and registers with these credentials.
protocol HostProvisioning: Sendable {
  /// Returns without waiting for the host to register.
  func launch(_ credentials: HostCredentials) async throws
}

struct HostCredentials: Hashable, Sendable {
  let sessionID: String
  let token: HostToken
}

struct HostSessionLauncher: AgentSessionLaunching {
  private let tokens: any HostTokenStoring
  private let provisioner: any HostProvisioning
  private let logger: Logger
  @Dependency(\.uuid)
  private var uuid

  init(tokens: any HostTokenStoring, provisioner: any HostProvisioning, logger: Logger) {
    self.tokens = tokens
    self.provisioner = provisioner
    self.logger = logger
  }

  /// Waits for the host without a time limit. Cancelling ends the session.
  func start() async throws -> any AgentSession {
    let credentials = HostCredentials(sessionID: uuid().uuidString, token: .random())
    let session = HostSession(id: credentials.sessionID, logger: logger) { [tokens] in tokens.revoke(credentials.token) }
    tokens.add(credentials.token, for: session)
    do {
      try await provisioner.launch(credentials)
      try await session.waitUntilStarted()
    } catch {
      await session.end(reason: error is CancellationError ? "The start was cancelled." : error.localizedDescription)
      throw error
    }
    return session
  }
}
