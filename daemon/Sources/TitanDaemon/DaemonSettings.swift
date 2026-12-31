import ClientProtocol

extension ConnectionSettings {
  /// The settings for the daemon. The token file is used only if the environment has no token and `generateToken` is true.
  public static func forDaemon(
    environment: [String: String],
    generateToken: Bool,
    tokenFile: ClientTokenFile = .standard
  ) throws -> Self {
    try Self(environment: environment) {
      guard generateToken else { throw DaemonError.missingToken }
      return try tokenFile.readOrCreate()
    }
  }
}
