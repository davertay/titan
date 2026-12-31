import ClientProtocol

extension ConnectionSettings {
  /// The settings for a client, with the token from the environment or else from the token file.
  static func forClient(environment: [String: String], tokenFile: ClientTokenFile) throws -> Self {
    try Self(environment: environment) {
      guard let token = try tokenFile.read() else { throw DaemonClientError.missingToken(path: tokenFile.path) }
      return token
    }
  }
}
