import ClientProtocol

/// Accepts the one token the daemon was started with.
struct SharedTokenAuthorizer: ClientAuthorizing {
  let token: ClientToken

  func isAuthorized(_ token: String) -> Bool {
    self.token.matches(token)
  }
}
