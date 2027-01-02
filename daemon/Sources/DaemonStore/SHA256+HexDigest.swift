import CryptoKit
import Foundation

extension SHA256 {
  static func hexDigest(of data: some Sequence<UInt8>) -> String {
    hash(data: Data(data)).map { String(format: "%02x", $0) }.joined()
  }
}
