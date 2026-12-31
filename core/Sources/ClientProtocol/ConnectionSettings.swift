import Foundation

/// Where the daemon listens and the token it expects. The daemon and its clients read the same settings.
public struct ConnectionSettings: Hashable, Sendable {
  public static let portVariable = "TITAN_PORT"
  public static let tokenVariable = "TITAN_CLIENT_TOKEN"
  public static let defaultPort = 8482
  /// The loopback address, so that other machines can't connect.
  public static let address = "127.0.0.1"
  /// The WebSocket path for clients.
  public static let clientPath = "/client"

  public var port: Int
  public var token: ClientToken

  public init(port: Int = Self.defaultPort, token: ClientToken) {
    self.port = port
    self.token = token
  }

  /// - Parameter fallbackToken: Finds a token when the environment has none. Not called otherwise.
  public init(environment: [String: String], fallbackToken: () throws -> ClientToken) throws {
    if let value = environment[Self.portVariable], !value.isEmpty {
      guard let port = Int(value), (1...65535).contains(port) else { throw ConnectionSettingsError.invalidPort(value) }
      self.port = port
    } else {
      self.port = Self.defaultPort
    }

    if let value = environment[Self.tokenVariable], !value.isEmpty {
      guard let token = ClientToken(rawValue: value) else { throw ConnectionSettingsError.invalidToken }
      self.token = token
    } else {
      self.token = try fallbackToken()
    }
  }
}

public enum ConnectionSettingsError: Error, Hashable, LocalizedError {
  case invalidPort(String)
  case invalidToken

  public var errorDescription: String? {
    switch self {
    case .invalidPort(let value):
      "\(ConnectionSettings.portVariable) must be a port number from 1 to 65535, but it is \"\(value)\"."
    case .invalidToken:
      "\(ConnectionSettings.tokenVariable) can contain only ASCII letters, digits and punctuation, with no spaces."
    }
  }
}
