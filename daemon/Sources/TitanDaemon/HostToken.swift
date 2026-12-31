import ClientProtocol

/// Never gives access as a client.
struct HostToken: SecretToken {
  let rawValue: String

  init?(rawValue: String) {
    guard Self.isValid(rawValue) else { return nil }
    self.rawValue = rawValue
  }
}
