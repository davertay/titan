import ClientProtocol
import Foundation

extension SecretToken {
  /// Makes a token from 256 bits of secure random data.
  static func random() -> Self {
    var generator = SystemRandomNumberGenerator()
    let bytes = (0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }
    guard let token = Self(rawValue: bytes.map { String(format: "%02x", $0) }.joined()) else {
      preconditionFailure("Hex digits are always a valid token")
    }
    return token
  }
}
