import ClientProtocol
import DaemonEvents
import Dependencies
import Foundation
import JSONCoding

/// Doesn't reconnect: once the connection ends, every call throws.
public actor DaemonClient {
  private let socket: any DaemonSocket
  private let uuid: UUIDGenerator
  /// By request ID, then by attempt, because a caller can send a command again while an earlier attempt is still waiting.
  private var waiting: [String: [Int: AsyncThrowingStream<Response, any Error>.Continuation]] = [:]
  private var attempts = 0
  private var ending: DaemonClientError?
  private var receiving: Task<Void, Never>?

  /// Connects with the port and token from the environment. Without a token there, it uses the one in the token file.
  public static func connect(
    environment: [String: String] = ProcessInfo.processInfo.environment,
    tokenFile: ClientTokenFile = .standard
  ) async throws -> DaemonClient {
    try await DaemonClient(settings: .forClient(environment: environment, tokenFile: tokenFile))
  }

  public init(settings: ConnectionSettings) async throws {
    try await self.init(settings: settings, connector: URLSessionSocket.connect)
  }

  init(settings: ConnectionSettings, connector: DaemonConnector) async throws {
    @Dependency(\.uuid)
    var uuid
    self.uuid = uuid
    let socket = try await connector(settings)
    self.socket = socket
    receiving = Task { [weak self] in
      while let text = try? await socket.receive() {
        guard let self else { return }
        await self.received(text)
      }
      await self?.end(with: .disconnected)
    }
  }

  deinit {
    receiving?.cancel()
    socket.close()
  }

  public func status() async throws -> DaemonStatus {
    guard case .status(let status) = try await send(.status) else { throw DaemonClientError.unexpectedReply }
    return status
  }

  /// Returns the new session's ID.
  public func startSession() async throws -> String {
    let responses = send { .command(.init(id: $0, command: .startSession)) }
    guard case .sessionStarted(let session) = try await Self.result(of: responses) else { throw DaemonClientError.unexpectedReply }
    return session.sessionID
  }

  /// Streams the reply's text as it arrives. The stream throws if the turn fails or the connection ends.
  /// The turn carries on in the daemon if the stream is dropped.
  public func sendPrompt(_ text: String, sessionID: String) -> some AsyncSequence<String, any Error> & Sendable {
    send { .command(.init(id: $0, command: .sendPrompt(.init(sessionID: sessionID, text: text)))) }
      .compactMap { response in
        switch response {
        case .update(let text): text
        case .result(.turnCompleted): nil
        case .result, .subscribed, .event: throw DaemonClientError.unexpectedReply
        }
      }
  }

  /// Sends a feature's command once. Throws `DaemonClientError.refused` if the daemon refuses it.
  ///
  /// The daemon may still run the command if this throws `disconnected` or is cancelled.
  ///
  /// - Parameter id: Identifies the command, which the daemon runs once however often it is sent. Without one, uses a new ID.
  public func send<Command: DaemonCommand>(_ command: Command, id: UUID? = nil) async throws -> CommandAccepted<Command.Result> {
    try await start(command, id: id).accepted()
  }

  /// Like `send`, but returns without waiting for the answer. Returns `nil` if the connection has ended, so nothing was sent.
  package func startIfOpen<Command: DaemonCommand>(_ command: Command, id: UUID) throws -> SentCommand<Command>? {
    ending == nil ? try start(command, id: id) : nil
  }

  private func start<Command: DaemonCommand>(_ command: Command, id: UUID?) throws -> SentCommand<Command> {
    let featureCommand = ClientCommand.FeatureCommand(name: Command.name, content: try JSONValue(encoding: command))
    return SentCommand(responses: send(id: id) { .command(.init(id: $0, command: .featureCommand(featureCommand))) })
  }

  /// Follows the daemon's event log from a position, or from its beginning. Returns once the daemon says where it starts.
  ///
  /// - Parameter position: Where the caller's copy of the log ends. `nil` if it has none.
  public func subscribe(from position: LogPosition? = nil) async throws -> EventSubscription {
    let responses = send { .subscribe(.init(id: $0, position: position)) }
    for try await response in responses {
      guard case .subscribed(let start) = response else { throw DaemonClientError.unexpectedReply }
      return EventSubscription(start: start, responses: responses)
    }
    // Only cancellation ends the stream without a response or an error.
    throw CancellationError()
  }

  /// Returns why the connection ended, once it has. Throws only if it is cancelled, which leaves the connection open.
  public func waitUntilClosed() async throws -> DaemonClientError {
    let (ends, continuation) = AsyncStream<Never>.makeStream()
    // Waiting for the task directly would ignore cancellation.
    Task { [receiving] in
      await receiving?.value
      continuation.finish()
    }
    for await _ in ends {}
    try Task.checkCancellation()
    return ending ?? .disconnected
  }

  public func close() {
    end(with: .disconnected)
  }

  func send(_ query: ClientQuery) async throws -> RequestResult {
    try await Self.result(of: send { .query(.init(id: $0, query: query)) })
  }

  enum Response: Sendable {
    case update(String)
    /// Always the last response.
    case result(RequestResult)
    /// Always the first response to a subscription, followed only by events.
    case subscribed(LogPosition)
    case event(LoggedEvent)
  }

  static func result(of responses: AsyncThrowingStream<Response, any Error>) async throws -> RequestResult {
    for try await response in responses {
      if case .result(let result) = response { return result }
    }
    // Only cancellation ends the stream without a result or an error.
    throw CancellationError()
  }

  private func send(id: UUID? = nil, _ request: (_ id: String) -> ClientRequest) -> AsyncThrowingStream<Response, any Error> {
    let (responses, continuation) = AsyncThrowingStream<Response, any Error>.makeStream()
    if let ending {
      continuation.finish(throwing: ending)
      return responses
    }
    let id = (id ?? uuid()).uuidString
    let request = request(id)
    attempts += 1
    let attempt = attempts
    waiting[id, default: [:]][attempt] = continuation
    let sending = Task {
      do {
        try await write(request)
      } catch {
        finish(id, throwing: DaemonClientError.disconnected)
      }
    }
    // Capturing self keeps the connection open for as long as someone is waiting.
    continuation.onTermination = { _ in
      Task {
        guard await self.stopWaiting(for: id, attempt: attempt), case .subscribe = request else { return }
        await sending.value
        try? await self.write(.unsubscribe(.init(id: id)))
      }
    }
    return responses
  }

  private func write(_ request: ClientRequest) async throws {
    try await socket.send(String(decoding: JSONEncoder().encode(request), as: UTF8.self))
  }

  private func received(_ text: String) {
    guard let reply = try? JSONDecoder().decode(ClientReply.self, from: Data(text.utf8)) else {
      end(with: .unexpectedReply)
      return
    }
    switch reply {
    case .update(let update):
      waiting[update.id]?.values.forEach { $0.yield(.update(update.text)) }
    case .reply(let reply):
      waiting[reply.id]?.values.forEach { $0.yield(.result(reply.result)) }
      finish(reply.id)
    case .subscribed(let subscribed):
      waiting[subscribed.id]?.values.forEach { $0.yield(.subscribed(subscribed.start)) }
    case .event(let event):
      waiting[event.id]?.values.forEach { $0.yield(.event(event.event)) }
    case .error(let failure):
      let error = DaemonClientError.refused(code: failure.code, message: failure.message)
      if let id = failure.id {
        finish(id, throwing: error)
      } else {
        end(with: error)
      }
    case .unknown:
      break
    }
  }

  private func finish(_ id: String, throwing error: (any Error)? = nil) {
    waiting.removeValue(forKey: id)?.values.forEach { $0.finish(throwing: error) }
  }

  /// Returns `false` if the responses had already ended.
  private func stopWaiting(for id: String, attempt: Int) -> Bool {
    let wasWaiting = waiting[id]?.removeValue(forKey: attempt) != nil
    if waiting[id]?.isEmpty == true { waiting[id] = nil }
    return wasWaiting
  }

  private func end(with error: DaemonClientError) {
    guard ending == nil else { return }
    ending = error
    socket.close()
    for id in Array(waiting.keys) {
      finish(id, throwing: error)
    }
  }
}
