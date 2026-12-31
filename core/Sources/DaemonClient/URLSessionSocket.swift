import ClientProtocol
import Foundation

/// The live `DaemonSocket`, built on `URLSessionWebSocketTask`.
struct URLSessionSocket: DaemonSocket {
  private let session: URLSession
  private let task: URLSessionWebSocketTask

  static func connect(_ settings: ConnectionSettings) async throws -> any DaemonSocket {
    var components = URLComponents()
    components.scheme = "ws"
    components.host = ConnectionSettings.address
    components.port = settings.port
    components.path = ConnectionSettings.clientPath
    guard let url = components.url else { throw DaemonClientError.unreachable(port: settings.port) }
    var request = URLRequest(url: url)
    request.setValue("Bearer \(settings.token.rawValue)", forHTTPHeaderField: "Authorization")

    let configuration = URLSessionConfiguration.ephemeral
    // Keeps the token on this machine even if the user has a system proxy.
    configuration.connectionProxyDictionary = [:]

    let (outcomes, continuation) = AsyncStream<Outcome>.makeStream()
    let session = URLSession(configuration: configuration, delegate: HandshakeDelegate(outcomes: continuation), delegateQueue: nil)
    let task = session.webSocketTask(with: request)
    let socket = Self(session: session, task: task)
    task.resume()

    let outcome = await outcomes.first { _ in true }
    if case .opened = outcome { return socket }
    socket.close()
    switch outcome {
    case .refused(status: 401): throw DaemonClientError.tokenRefused
    case .refused(let status): throw DaemonClientError.unexpectedResponse(port: settings.port, status: status)
    case .failed: throw DaemonClientError.unreachable(port: settings.port)
    case .opened, nil: throw CancellationError()
    }
  }

  func send(_ text: String) async throws {
    try await task.send(.string(text))
  }

  func receive() async throws -> String {
    switch try await task.receive() {
    case .string(let text): text
    case .data(let data): String(decoding: data, as: UTF8.self)
    @unknown default: throw DaemonClientError.unexpectedReply
    }
  }

  func close() {
    task.cancel(with: .normalClosure, reason: nil)
    session.finishTasksAndInvalidate()
  }

  private enum Outcome {
    case opened
    case refused(status: Int)
    case failed
  }

  private final class HandshakeDelegate: NSObject, URLSessionWebSocketDelegate {
    private let outcomes: AsyncStream<Outcome>.Continuation

    init(outcomes: AsyncStream<Outcome>.Continuation) {
      self.outcomes = outcomes
    }

    func urlSession(_ session: URLSession, webSocketTask: URLSessionWebSocketTask, didOpenWithProtocol protocol: String?) {
      outcomes.yield(.opened)
      outcomes.finish()
    }

    func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: (any Error)?) {
      if let response = task.response as? HTTPURLResponse, response.statusCode != 101 {
        outcomes.yield(.refused(status: response.statusCode))
      } else {
        outcomes.yield(.failed)
      }
      outcomes.finish()
    }
  }
}
