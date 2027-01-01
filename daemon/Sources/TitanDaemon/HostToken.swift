import ClientProtocol
import Foundation

/// Never gives access as a client.
struct HostToken: SecretToken {
  let rawValue: String

  init?(rawValue: String) {
    guard Self.isValid(rawValue) else { return nil }
    self.rawValue = rawValue
  }

  /// Replaces the token wherever the text contains it.
  func redacted(in text: Data) -> Data {
    let token = Data(rawValue.utf8)
    var text = text
    while let range = text.range(of: token) {
      text.replaceSubrange(range, with: Data("<token>".utf8))
    }
    return text
  }

  func redacted(in text: String) -> String {
    String(decoding: redacted(in: Data(text.utf8)), as: UTF8.self)
  }
}
