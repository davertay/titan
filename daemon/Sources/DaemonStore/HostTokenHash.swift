import ClientProtocol
import CryptoKit

/// Recognises a host's token without holding it.
public struct HostTokenHash: Hashable, Sendable {
  let rawValue: String

  public init(of token: some SecretToken) {
    rawValue = SHA256.hexDigest(of: token.rawValue.utf8)
  }

  init(saved rawValue: String) {
    self.rawValue = rawValue
  }
}
