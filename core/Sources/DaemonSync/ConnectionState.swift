import ClientProtocol
import DaemonClient
import Foundation

public enum ConnectionState: Hashable, Sendable {
  /// The daemon has accepted the copy's subscription, so the copy is following its log. Once syncing has stopped at an
  /// event, the daemon has answered a request instead.
  case connected
  /// `since` is when the last connection was lost, or when the client was created if it has had none. Failed attempts don't change it.
  case disconnected(since: Date, reason: DisconnectionReason)
}

public enum DisconnectionReason: Hashable, Sendable, CustomStringConvertible {
  case notConnectedYet
  case stopped
  case connection(DaemonClientError)
  case settings(ConnectionSettingsError)
  case tokenFile(ClientTokenFileError)
  case copy(SyncedCopyError)
  case other(String)

  init(_ error: any Error) {
    self =
      switch error {
      case let error as DaemonClientError: .connection(error)
      case let error as ConnectionSettingsError: .settings(error)
      case let error as ClientTokenFileError: .tokenFile(error)
      case let error as SyncedCopyError: .copy(error)
      default: .other(error.localizedDescription)
      }
  }

  public var description: String {
    switch self {
    case .notConnectedYet: "Titan hasn't connected to its daemon yet."
    case .stopped: "Titan stopped syncing with its daemon."
    case .connection(let error): error.localizedDescription
    case .settings(let error): error.localizedDescription
    case .tokenFile(let error): error.localizedDescription
    case .copy(let error): error.localizedDescription
    case .other(let message): message
    }
  }
}
