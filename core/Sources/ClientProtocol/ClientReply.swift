import JSONCoding

/// A message from the daemon to a client.
public enum ClientReply: Codable, Hashable, Sendable {
  case update(Update)
  case reply(Reply)
  case subscribed(Subscribed)
  case event(Event)
  /// The connection stays open.
  case error(Failure)
  /// A `type` this version doesn't know.
  case unknown(type: String)

  /// The next piece of a prompt's reply.
  public struct Update: Codable, Hashable, Sendable {
    public var id: String
    public var text: String

    public init(id: String, text: String) {
      self.id = id
      self.text = text
    }
  }

  public struct Reply: Codable, Hashable, Sendable {
    public var id: String
    public var result: RequestResult

    public init(id: String, result: RequestResult) {
      self.id = id
      self.result = result
    }
  }

  /// The first answer to a subscription.
  public struct Subscribed: Codable, Hashable, Sendable {
    public var id: String
    /// The position the client sent, if this log has it. Otherwise the beginning of this log, and the client's copy is no longer good.
    public var start: LogPosition

    public init(id: String, start: LogPosition) {
      self.id = id
      self.start = start
    }
  }

  /// The next event of a subscription.
  public struct Event: Codable, Hashable, Sendable {
    public var id: String
    public var event: LoggedEvent

    public init(id: String, event: LoggedEvent) {
      self.id = id
      self.event = event
    }
  }

  public struct Failure: Codable, Hashable, Sendable {
    /// `nil` if the daemon couldn't read the request's id.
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
    case "update": self = .update(try Update(from: decoder))
    case "reply": self = .reply(try Reply(from: decoder))
    case "subscribed": self = .subscribed(try Subscribed(from: decoder))
    case "event": self = .event(try Event(from: decoder))
    case "error": self = .error(try Failure(from: decoder))
    case let type: self = .unknown(type: type)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .update(let update):
      try container.encode("update", forKey: .type)
      try update.encode(to: encoder)
    case .reply(let reply):
      try container.encode("reply", forKey: .type)
      try reply.encode(to: encoder)
    case .subscribed(let subscribed):
      try container.encode("subscribed", forKey: .type)
      try subscribed.encode(to: encoder)
    case .event(let event):
      try container.encode("event", forKey: .type)
      try event.encode(to: encoder)
    case .error(let failure):
      try container.encode("error", forKey: .type)
      try failure.encode(to: encoder)
    case .unknown(let type):
      try container.encode(type, forKey: .type)
    }
  }
}

/// Clients must accept codes they don't know.
public struct ErrorCode: RawRepresentable, Codable, Hashable, Sendable {
  public var rawValue: String

  public init(rawValue: String) {
    self.rawValue = rawValue
  }

  /// The daemon doesn't know this type of request.
  public static let unsupported = Self(rawValue: "unsupported")
  /// The request isn't a well-formed message.
  public static let invalid = Self(rawValue: "invalid")
  /// No session with this ID is running. It may have ended.
  public static let unknownSession = Self(rawValue: "unknownSession")
  /// The session is still running an earlier prompt.
  public static let busySession = Self(rawValue: "busySession")
  public static let launchFailed = Self(rawValue: "launchFailed")
  /// Updates may have been sent before the turn failed.
  public static let turnFailed = Self(rawValue: "turnFailed")
  /// The turn carries on, but no more updates will arrive. The session keeps its ID, and is busy until the turn ends.
  public static let daemonRestarting = Self(rawValue: "daemonRestarting")
  /// A feature's command broke and changed nothing. Sending it again with the same ID runs it again.
  public static let commandFailed = Self(rawValue: "commandFailed")
  /// The ID belongs to another feature command. Send this one with a new ID.
  public static let reusedID = Self(rawValue: "reusedId")
  /// A feature's command with this ID already ran, but its saved result can't be read. Sending it with a new ID does the work again.
  public static let unreadableResult = Self(rawValue: "unreadableResult")
  /// The daemon couldn't read its event log. Events may have been sent before that.
  public static let subscriptionFailed = Self(rawValue: "subscriptionFailed")
}

public enum RequestResult: Codable, Hashable, Sendable {
  case status(DaemonStatus)
  case sessionStarted(SessionStarted)
  case turnCompleted
  /// The result of a feature's command.
  case commandAccepted(CommandAccepted<JSONValue>)
  case unknown(type: String)

  private enum CodingKeys: String, CodingKey {
    case type
  }

  public init(from decoder: any Decoder) throws {
    let container = try decoder.container(keyedBy: CodingKeys.self)
    switch try container.decode(String.self, forKey: .type) {
    case "status": self = .status(try DaemonStatus(from: decoder))
    case "sessionStarted": self = .sessionStarted(try SessionStarted(from: decoder))
    case "turnCompleted": self = .turnCompleted
    case "commandAccepted": self = .commandAccepted(try CommandAccepted(from: decoder))
    case let type: self = .unknown(type: type)
    }
  }

  public func encode(to encoder: any Encoder) throws {
    var container = encoder.container(keyedBy: CodingKeys.self)
    switch self {
    case .status(let status):
      try container.encode("status", forKey: .type)
      try status.encode(to: encoder)
    case .sessionStarted(let session):
      try container.encode("sessionStarted", forKey: .type)
      try session.encode(to: encoder)
    case .turnCompleted:
      try container.encode("turnCompleted", forKey: .type)
    case .commandAccepted(let accepted):
      try container.encode("commandAccepted", forKey: .type)
      try accepted.encode(to: encoder)
    case .unknown(let type):
      try container.encode(type, forKey: .type)
    }
  }
}

public struct SessionStarted: Codable, Hashable, Sendable {
  public var sessionID: String

  public init(sessionID: String) {
    self.sessionID = sessionID
  }

  private enum CodingKeys: String, CodingKey {
    case sessionID = "sessionId"
  }
}

public struct CommandAccepted<Result: Codable & Sendable>: Codable, Sendable {
  public var result: Result
  /// The sequence number of the last event that the command appended. `nil` if it appended none.
  public var lastEvent: Int?

  public init(result: Result, lastEvent: Int?) {
    self.result = result
    self.lastEvent = lastEvent
  }

  private enum CodingKeys: String, CodingKey {
    case result = "content"
    case lastEvent
  }
}

extension CommandAccepted: Equatable where Result: Equatable {}
extension CommandAccepted: Hashable where Result: Hashable {}

public struct DaemonStatus: Codable, Hashable, Sendable {
  public var version: String
  public var pid: Int
  /// Whole seconds since the daemon started.
  public var uptime: Int
  /// Open client connections, including the one that asked.
  public var clients: Int
  public var hosts: Int

  public init(version: String, pid: Int, uptime: Int, clients: Int, hosts: Int) {
    self.version = version
    self.pid = pid
    self.uptime = uptime
    self.clients = clients
    self.hosts = hosts
  }
}
