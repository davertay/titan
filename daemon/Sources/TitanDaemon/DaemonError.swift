import ClientProtocol
import Foundation

public enum DaemonError: Error, Hashable, LocalizedError {
  case missingToken
  case portInUse(Int)
  case tokenFileNotCreated(path: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .missingToken:
      "There is no client token. Set \(ConnectionSettings.tokenVariable), or pass --generate-token to create one and keep it in a file."
    case .portInUse(let port):
      "Port \(port) is already in use. Stop the other program, or set \(ConnectionSettings.portVariable) to a free port."
    case .tokenFileNotCreated(let path, let reason):
      "Can't create the token file \(path): \(reason)"
    }
  }
}
