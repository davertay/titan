import ClientProtocol

extension ConnectionSettings {
  static func forClient(environment: [String: String], tokenFile: ClientTokenFile) throws -> Self {
    try Self(environment: environment) {
      guard let token = try tokenFile.read() else { throw DaemonClientError.missingToken(path: tokenFile.path) }
      return token
    }
  }
}
