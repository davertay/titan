/// A message from a client to the daemon.
public enum ClientRequest: Codable, Hashable, Sendable {
  /// Asks for information. Queries only read, and are never saved.
  case query(Query)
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

  private enum CodingKeys: String, CodingKey {
    case type
    case id
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "query": self = .query(try Query(from: decoder))
    case let type: self = .unknown(type: type, id: try container.decodeIfPresent(String.self, forKey: .id))
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .query(let query):
      try container.encode("query", forKey: .type)
      try query.encode(to: encoder)
    case .unknown(let type, let id):
      try container.encode(type, forKey: .type)
      try container.encodeIfPresent(id, forKey: .id)
    }
  }
}

public enum ClientQuery: Codable, Hashable, Sendable {
  case status
  /// A `type` this version doesn't know.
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
