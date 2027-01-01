import JSONCoding

/// Every query and command gets exactly one final message: a `reply` or an `error`.
///
/// A subscription gets one `subscribed`, then an `event` for each event, and never a `reply`. It stays open until the client
/// unsubscribes or the connection ends. An `error` means that it couldn't start or carry on, and is its final message.
/// Unsubscribing gets no answer.
public enum ClientRequest: Codable, Hashable, Sendable {
  /// Queries only read, and are never saved.
  case query(Query)
  case command(Command)
  case subscribe(Subscribe)
  case unsubscribe(Unsubscribe)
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
    /// A new UUID for each command, created by the client and reused only to retry it. Saved IDs are shared by all clients.
    /// Every message back carries the same id.
    public var id: String
    public var command: ClientCommand

    public init(id: String, command: ClientCommand) {
      self.id = id
      self.command = command
    }
  }

  /// Asks for every event after a position, including those that are still to come.
  public struct Subscribe: Codable, Hashable, Sendable {
    /// Created by the client, and used for only one subscription on a connection. Every message back carries the same id.
    public var id: String
    /// Where the client's copy of the log ends. `nil` if it has none.
    public var position: LogPosition?

    public init(id: String, position: LogPosition?) {
      self.id = id
      self.position = position
    }
  }

  public struct Unsubscribe: Codable, Hashable, Sendable {
    /// The subscription's id. Events that the daemon has already sent can still arrive.
    public var id: String

    public init(id: String) {
      self.id = id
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
    case "subscribe": self = .subscribe(try Subscribe(from: decoder))
    case "unsubscribe": self = .unsubscribe(try Unsubscribe(from: decoder))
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
    case .subscribe(let subscribe):
      try container.encode("subscribe", forKey: .type)
      try subscribe.encode(to: encoder)
    case .unsubscribe(let unsubscribe):
      try container.encode("unsubscribe", forKey: .type)
      try unsubscribe.encode(to: encoder)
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
  /// A command that a feature defines, or one that this version doesn't know.
  case featureCommand(FeatureCommand)

  /// No feature's command can have one of these names.
  public static let reservedNames = Set(ReservedName.allCases.map(\.rawValue))

  private enum ReservedName: String, CaseIterable {
    case startSession
    case sendPrompt
  }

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

  public struct FeatureCommand: Codable, Hashable, Sendable {
    public var name: String
    /// The command itself. `null` if the message has none.
    public var content: JSONValue

    public init(name: String, content: JSONValue) {
      self.name = name
      self.content = content
    }

    private enum CodingKeys: String, CodingKey {
      case name = "type"
      case content
    }

    public init(from decoder: any Decoder) throws {
      let container = try decoder.container(keyedBy: CodingKeys.self)
      name = try container.decode(String.self, forKey: .name)
      content = try container.decodeIfPresent(JSONValue.self, forKey: .content) ?? .null
    }

    public func encode(to encoder: any Encoder) throws {
      var container = encoder.container(keyedBy: CodingKeys.self)
      try container.encode(name, forKey: .name)
      if content != .null { try container.encode(content, forKey: .content) }
    }
  }

  private enum CodingKeys: String, CodingKey {
    case type
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch ReservedName(rawValue: try container.decode(String.self, forKey: .type)) {
    case .startSession: self = .startSession
    case .sendPrompt: self = .sendPrompt(try Prompt(from: decoder))
    case nil: self = .featureCommand(try FeatureCommand(from: decoder))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .startSession:
      try container.encode(ReservedName.startSession.rawValue, forKey: .type)
    case .sendPrompt(let prompt):
      try container.encode(ReservedName.sendPrompt.rawValue, forKey: .type)
      try prompt.encode(to: encoder)
    case .featureCommand(let command):
      try command.encode(to: encoder)
    }
  }
}
