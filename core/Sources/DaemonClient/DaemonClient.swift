import ClientProtocol
import Dependencies
import Foundation

/// Doesn't reconnect: once the connection ends, every call throws.
public actor DaemonClient {
  private let socket: any DaemonSocket
  private let uuid: UUIDGenerator
  private var waiting: [String: AsyncThrowingStream<Response, any Error>.Continuation] = [:]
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
        case .result: throw DaemonClientError.unexpectedReply
        }
      }
  }

  public func close() {
    end(with: .disconnected)
  }

  func send(_ query: ClientQuery) async throws -> RequestResult {
    try await Self.result(of: send { .query(.init(id: $0, query: query)) })
  }

  private enum Response {
    case update(String)
    /// Always the last response.
    case result(RequestResult)
  }

  private static func result(of responses: AsyncThrowingStream<Response, any Error>) async throws -> RequestResult {
    for try await response in responses {
      if case .result(let result) = response { return result }
    }
    // Only cancellation ends the stream without a result or an error.
    throw CancellationError()
  }

  private func send(_ request: (_ id: String) -> ClientRequest) -> AsyncThrowingStream<Response, any Error> {
    let (responses, continuation) = AsyncThrowingStream<Response, any Error>.makeStream()
    if let ending {
      continuation.finish(throwing: ending)
      return responses
    }
    let id = uuid().uuidString
    let request = request(id)
    waiting[id] = continuation
    // Capturing self keeps the connection open for as long as someone is waiting.
    continuation.onTermination = { _ in
      Task { await self.finish(id) }
    }
    Task {
      do {
        try await socket.send(String(decoding: JSONEncoder().encode(request), as: UTF8.self))
      } catch {
        finish(id, throwing: DaemonClientError.disconnected)
      }
    }
    return responses
  }

  private func received(_ text: String) {
    guard let reply = try? JSONDecoder().decode(ClientReply.self, from: Data(text.utf8)) else {
      end(with: .unexpectedReply)
      return
    }
    switch reply {
    case .update(let update):
      waiting[update.id]?.yield(.update(update.text))
    case .reply(let reply):
      waiting[reply.id]?.yield(.result(reply.result))
      finish(reply.id)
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
    waiting.removeValue(forKey: id)?.finish(throwing: error)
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
