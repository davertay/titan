import ClientProtocol

/// The secret one host presents to the daemon. It never gives access as a client.
struct HostToken: SecretToken {
  let rawValue: String

  init?(rawValue: String) {
    guard Self.isValid(rawValue) else { return nil }
    self.rawValue = rawValue
  }
}
