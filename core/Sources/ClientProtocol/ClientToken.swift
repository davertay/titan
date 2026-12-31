/// The secret a client presents to the daemon.
public struct ClientToken: SecretToken {
  public let rawValue: String

  public init?(rawValue: String) {
    guard Self.isValid(rawValue) else { return nil }
    self.rawValue = rawValue
  }
}
