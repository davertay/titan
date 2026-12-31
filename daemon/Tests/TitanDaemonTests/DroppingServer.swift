import Network
import Synchronization

/// Accepts WebSockets on a free loopback port, and drops each connection when its first message arrives.
final class DroppingServer: Sendable {
  private let listener: NWListener
  private let received = Mutex(0)

  init() throws {
    let parameters = NWParameters.tcp
    parameters.defaultProtocolStack.applicationProtocols.insert(NWProtocolWebSocket.Options(), at: 0)
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }

  deinit {
    listener.cancel()
  }

  var receivedMessages: Int { received.withLock { $0 } }

  /// Returns the port once the server accepts connections.
  func start() async throws -> Int {
    listener.newConnectionHandler = { [weak self] connection in
      connection.receiveMessage { _, _, _, error in
        if error == nil { self?.received.withLock { $0 += 1 } }
        connection.forceCancel()
      }
      connection.start(queue: .global())
    }
    let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
    listener.stateUpdateHandler = { continuation.yield($0) }
    listener.start(queue: .global())
    for await state in states {
      switch state {
      case .ready: return Int(listener.port?.rawValue ?? 0)
      case .failed(let error), .waiting(let error): throw error
      default: continue
      }
    }
    throw CancellationError()
  }
}
