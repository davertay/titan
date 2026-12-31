import Foundation

/// The file that shares a generated client token with clients on this Mac. Only the daemon writes it.
public struct ClientTokenFile: Hashable, Sendable {
  public static let standard = Self(url: .applicationSupportDirectory.appending(path: "Titan/client-token", directoryHint: .notDirectory))

  public let url: URL

  public init(url: URL) {
    self.url = url
  }

  public var path: String { url.path(percentEncoded: false) }

  /// Returns `nil` if the file doesn't exist.
  public func read() throws(ClientTokenFileError) -> ClientToken? {
    let data: Data
    do {
      data = try Data(contentsOf: url)
    } catch CocoaError.fileReadNoSuchFile {
      return nil
    } catch {
      throw .unreadable(path: path, reason: error.localizedDescription)
    }
    let value = String(decoding: data, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    guard !value.isEmpty else { throw .empty(path: path) }
    guard let token = ClientToken(rawValue: value) else { throw .invalid(path: path) }
    return token
  }
}

public enum ClientTokenFileError: Error, Hashable, LocalizedError {
  case empty(path: String)
  case invalid(path: String)
  case unreadable(path: String, reason: String)

  public var errorDescription: String? {
    switch self {
    case .empty(let path):
      "The token file \(path) is empty. Delete it, then restart titand with --generate-token to create a new one."
    case .invalid(let path):
      "The token file \(path) doesn't hold a valid token. Delete it, then restart titand with --generate-token to create a new one."
    case .unreadable(let path, let reason):
      "Can't read the token file \(path): \(reason)"
    }
  }
}
