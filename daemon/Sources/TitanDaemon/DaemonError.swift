import ClientProtocol
import Foundation

public enum DaemonError: Error, Hashable, LocalizedError {
  case portInUse(Int)

  public var errorDescription: String? {
    switch self {
    case .portInUse(let port):
      "Port \(port) is already in use. Stop the other program, or set \(ConnectionSettings.portVariable) to a free port."
    }
  }
}
