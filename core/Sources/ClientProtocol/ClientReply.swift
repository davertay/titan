/// A message from the daemon to a client.
public enum ClientReply: Codable, Hashable, Sendable {
  /// The answer to a query.
  case reply(Reply)
  /// The daemon couldn't carry out a request. The connection stays open.
  case error(Failure)
  /// A `type` this version doesn't know.
  case unknown(type: String)

  public struct Reply: Codable, Hashable, Sendable {
    /// The id of the request this answers.
    public var id: String
    public var result: QueryResult

    public init(id: String, result: QueryResult) {
      self.id = id
      self.result = result
    }
  }

  public struct Failure: Codable, Hashable, Sendable {
    /// The id of the request this answers, or `nil` if the daemon couldn't read one.
    public var id: String?
    public var code: ErrorCode
    public var message: String

    public init(id: String?, code: ErrorCode, message: String) {
      self.id = id
      self.code = code
      self.message = message
    }
  }

  private enum CodingKeys: String, CodingKey {
    case type
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "reply": self = .reply(try Reply(from: decoder))
    case "error": self = .error(try Failure(from: decoder))
    case let type: self = .unknown(type: type)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .reply(let reply):
      try container.encode("reply", forKey: .type)
      try reply.encode(to: encoder)
    case .error(let failure):
      try container.encode("error", forKey: .type)
      try failure.encode(to: encoder)
    case .unknown(let type):
      try container.encode(type, forKey: .type)
    }
  }
}

/// Why the daemon refused a request. Clients must accept codes they don't know.
public struct ErrorCode: RawRepresentable, Codable, Hashable, Sendable {
  public var rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  /// The daemon doesn't know this type of request.
  public static let unsupported = Self(rawValue: "unsupported")
  /// The request isn't a well-formed message.
  public static let invalid = Self(rawValue: "invalid")
}

public enum QueryResult: Codable, Hashable, Sendable {
  case status(DaemonStatus)
  /// A `type` this version doesn't know.
  case unknown(type: String)

  private enum CodingKeys: String, CodingKey {
    case type
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "status": self = .status(try DaemonStatus(from: decoder))
    case let type: self = .unknown(type: type)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .status(let status):
      try container.encode("status", forKey: .type)
      try status.encode(to: encoder)
    case .unknown(let type):
      try container.encode(type, forKey: .type)
    }
  }
}

public struct DaemonStatus: Codable, Hashable, Sendable {
  public var version: String
  public var pid: Int
  /// Whole seconds since the daemon started.
  public var uptime: Int
  /// Open client connections, including the one that asked.
  public var clients: Int
  /// Open host connections.
  public var hosts: Int

  public init(version: String, pid: Int, uptime: Int, clients: Int, hosts: Int) {
    self.version = version
    self.pid = pid
    self.uptime = uptime
    self.clients = clients
    self.hosts = hosts
  }
}
