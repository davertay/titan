import ClientProtocol
import DaemonStore
import HostProtocol

enum Peer: Hashable, Sendable {
  case client
  case host
}

protocol ClientAuthorizing: Sendable {
  func isAuthorized(_ token: String) -> Bool
}

/// Tokens can be added and revoked while the daemon runs. Only their hashes are kept, because a restarted daemon has nothing else.
protocol HostTokenStoring: Sendable {
  func add(_ hash: HostTokenHash, for session: HostSession)
  func revoke(_ hash: HostTokenHash)
  /// Returns `nil` if the token is unknown or revoked.
  func session(for token: HostToken) -> HostSession?
}

/// `HostMessageStore` documents what each method must do.
protocol HostMessageSaving: Sendable {
  func saveSession(id: String, tokenHash: HostTokenHash) async throws
  func removeSession(id: String) async throws
  func save(_ command: DaemonMessage.Command, sessionID: String) async throws
  func save(_ events: [HostMessage.Event], sessionID: String) async throws
}

extension HostMessageStore: HostMessageSaving {}

/// Each `opened` must be followed by one `closed`.
protocol ConnectionCounting: Sendable {
  func opened(_ peer: Peer)
  func closed(_ peer: Peer)
  func count(of peer: Peer) -> Int
}

protocol StatusReporting: Sendable {
  func status() -> DaemonStatus
}
