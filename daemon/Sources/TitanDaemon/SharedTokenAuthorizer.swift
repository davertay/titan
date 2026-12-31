import ClientProtocol

struct SharedTokenAuthorizer: ClientAuthorizing {
  let token: ClientToken

  func isAuthorized(_ token: String) -> Bool {
    self.token.matches(token)
  }
}
