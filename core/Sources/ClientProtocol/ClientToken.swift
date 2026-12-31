/// The secret a client presents to the daemon. Printing or dumping it never reveals the value.
public struct ClientToken: Hashable, Sendable {
  public let rawValue: String

  /// Returns `nil` unless the value can be sent unchanged in an HTTP header:
  /// not empty, and only visible ASCII characters.
  public init?(rawValue: String) {
    guard !rawValue.isEmpty, rawValue.utf8.allSatisfy({ (0x21...0x7E).contains($0) }) else { return nil }
    self.rawValue = rawValue
  }

  /// Compares in a time that doesn't depend on how much of the candidate is right.
  public func matches(_ candidate: String) -> Bool {
    let expected = Array(rawValue.utf8)
    let actual = Array(candidate.utf8)
    guard expected.count == actual.count else { return false }
    return zip(expected, actual).reduce(0) { $0 | ($1.0 ^ $1.1) } == 0
  }
}

extension ClientToken: CustomStringConvertible, CustomDebugStringConvertible, CustomReflectable {
  public var description: String { "<redacted>" }
  public var debugDescription: String { description }
  public var customMirror: Mirror { Mirror(self, children: []) }
}
