import ClientProtocol
import Foundation

public enum DaemonClientError: Error, Hashable, LocalizedError {
  /// There is no token in the environment, and no token file at this path.
  case missingToken(path: String)
  case unreachable(port: Int)
  case tokenRefused
  /// Something answered on the port, but it didn't open a WebSocket.
  case unexpectedResponse(port: Int, status: Int)
  /// The connection ended before the reply arrived.
  case disconnected
  /// The daemon answered the request with an error.
  case refused(code: ErrorCode, message: String)
  /// The daemon sent something this client can't read.
  case unexpectedReply

  public var errorDescription: String? {
    switch self {
    case .missingToken(let path):
      "There is no token for the Titan daemon. Set \(ConnectionSettings.tokenVariable) to the daemon's token, or start titand with --generate-token to create \(path)."
    case .unreachable(let port):
      "Can't reach the Titan daemon on port \(port). Check that titand is running and that \(ConnectionSettings.portVariable) matches."
    case .tokenRefused:
      "The Titan daemon refused the token. Check that \(ConnectionSettings.tokenVariable) matches the daemon's, or unset it to use the token file."
    case .unexpectedResponse(let port, let status):
      "The server on port \(port) answered with HTTP status \(status). It may not be the Titan daemon."
    case .disconnected:
      "The Titan daemon closed the connection before it replied."
    case .refused(let code, let message):
      "The Titan daemon refused the request (\(code.rawValue)): \(message)"
    case .unexpectedReply:
      "The Titan daemon sent a reply this client doesn't understand."
    }
  }
}
