import ClientProtocol
import Dependencies
import Foundation

/// A connection to the daemon. It doesn't reconnect: once the connection ends, every call throws.
public actor DaemonClient {
  private let socket: any DaemonSocket
  private let uuid: UUIDGenerator
  private var waiting: [String: CheckedContinuation<QueryResult, any Error>] = [:]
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

  public init(settings: ConnectionSettings, connector: DaemonConnector) async throws {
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

  public func close() {
    end(with: .disconnected)
  }

  func send(_ query: ClientQuery) async throws -> QueryResult {
    if let ending { throw ending }
    let id = uuid().uuidString
    let request = try JSONEncoder().encode(ClientRequest.query(.init(id: id, query: query)))
    let text = String(decoding: request, as: UTF8.self)
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation { continuation in
        waiting[id] = continuation
        Task {
          do {
            try await socket.send(text)
          } catch {
            resume(id, with: .failure(DaemonClientError.disconnected))
          }
        }
      }
    } onCancel: {
      Task { await self.resume(id, with: .failure(CancellationError())) }
    }
  }

  private func received(_ text: String) {
    guard let reply = try? JSONDecoder().decode(ClientReply.self, from: Data(text.utf8)) else {
      end(with: .unexpectedReply)
      return
    }
    switch reply {
    case .reply(let reply):
      resume(reply.id, with: .success(reply.result))
    case .error(let failure):
      let error = DaemonClientError.refused(code: failure.code, message: failure.message)
      if let id = failure.id {
        resume(id, with: .failure(error))
      } else {
        end(with: error)
      }
    case .unknown:
      break
    }
  }

  private func resume(_ id: String, with result: Result<QueryResult, any Error>) {
    waiting.removeValue(forKey: id)?.resume(with: result)
  }

  private func end(with error: DaemonClientError) {
    guard ending == nil else { return }
    ending = error
    socket.close()
    for id in Array(waiting.keys) {
      resume(id, with: .failure(error))
    }
  }
}
