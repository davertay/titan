/// Every request gets exactly one final message: a `reply` or an `error`.
public enum ClientRequest: Codable, Hashable, Sendable {
  /// Queries only read, and are never saved.
  case query(Query)
  case command(Command)
  /// A `type` this version doesn't know.
  case unknown(type: String, id: String?)

  public struct Query: Codable, Hashable, Sendable {
    /// Created by the client. The reply carries the same id.
    public var id: String
    public var query: ClientQuery

    public init(id: String, query: ClientQuery) {
      self.id = id
      self.query = query
    }
  }

  public struct Command: Codable, Hashable, Sendable {
    /// Created by the client. Every message back carries the same id.
    public var id: String
    public var command: ClientCommand

    public init(id: String, command: ClientCommand) {
      self.id = id
      self.command = command
    }
  }

  private enum CodingKeys: String, CodingKey {
    case type
    case id
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "query": self = .query(try Query(from: decoder))
    case "command": self = .command(try Command(from: decoder))
    case let type: self = .unknown(type: type, id: try container.decodeIfPresent(String.self, forKey: .id))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .query(let query):
      try container.encode("query", forKey: .type)
      try query.encode(to: encoder)
    case .command(let command):
      try container.encode("command", forKey: .type)
      try command.encode(to: encoder)
    case .unknown(let type, let id):
      try container.encode(type, forKey: .type)
      try container.encodeIfPresent(id, forKey: .id)
    }
  }
}

public enum ClientQuery: Codable, Hashable, Sendable {
  case status
  case unknown(type: String)

  private enum CodingKeys: String, CodingKey {
    case type
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "status": self = .status
    case let type: self = .unknown(type: type)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .status: try container.encode("status", forKey: .type)
    case .unknown(let type): try container.encode(type, forKey: .type)
    }
  }
}

public enum ClientCommand: Codable, Hashable, Sendable {
  case startSession
  /// Any number of `update` messages come before the final one.
  case sendPrompt(Prompt)
  case unknown(type: String)

  public struct Prompt: Codable, Hashable, Sendable {
    public var sessionID: String
    public var text: String

    public init(sessionID: String, text: String) {
      self.sessionID = sessionID
      self.text = text
    }

    private enum CodingKeys: String, CodingKey {
      case sessionID = "sessionId"
      case text
    }
  }

  private enum CodingKeys: String, CodingKey {
    case type
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "startSession": self = .startSession
    case "sendPrompt": self = .sendPrompt(try Prompt(from: decoder))
    case let type: self = .unknown(type: type)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .startSession:
      try container.encode("startSession", forKey: .type)
    case .sendPrompt(let prompt):
      try container.encode("sendPrompt", forKey: .type)
      try prompt.encode(to: encoder)
    case .unknown(let type):
      try container.encode(type, forKey: .type)
    }
  }
}
