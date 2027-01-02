import Network
import Synchronization

/// Passes TCP connections on to the daemon until the test drops or silences them, which loses whatever is on its way.
final class DroppingProxy: Sendable {
  private struct State {
    var daemon: NWEndpoint.Port?
    var links: [Link] = []
    var accepted = 0
  }

  /// A host's connection and the one to the daemon that it is passed on to.
  private final class Link: Sendable {
    let host: NWConnection
    let daemon: NWConnection
    private let silenced = Mutex(false)

    init(host: NWConnection, daemon: NWConnection) {
      self.host = host
      self.daemon = daemon
    }

    func silence() {
      silenced.withLock { $0 = true }
    }

    func pass(from source: NWConnection, to destination: NWConnection) {
      source.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { data, _, isComplete, error in
        if let data, !self.silenced.withLock({ $0 }) { destination.send(content: data, completion: .idempotent) }
        if isComplete || error != nil {
          destination.cancel()
        } else {
          self.pass(from: source, to: destination)
        }
      }
    }
  }

  private let listener: NWListener
  private let state = Mutex(State())
  private let queue = DispatchQueue(label: "DroppingProxy")

  init() throws {
    let parameters = NWParameters.tcp
    parameters.requiredLocalEndpoint = .hostPort(host: "127.0.0.1", port: .any)
    listener = try NWListener(using: parameters)
  }

  deinit {
    listener.cancel()
    dropConnections()
  }

  var acceptedConnections: Int { state.withLock { $0.accepted } }

  /// Waits until the proxy has accepted this many in total.
  func waitForConnections(_ count: Int) async throws {
    while acceptedConnections < count { try await Task.sleep(for: .milliseconds(5)) }
  }

  /// Returns the port once the proxy accepts connections.
  func start() async throws -> Int {
    listener.newConnectionHandler = { [weak self] in self?.accept($0) }
    let (states, continuation) = AsyncStream<NWListener.State>.makeStream()
    listener.stateUpdateHandler = { continuation.yield($0) }
    listener.start(queue: queue)
    for await state in states {
      switch state {
      case .ready: return Int(listener.port?.rawValue ?? 0)
      case .failed(let error), .waiting(let error): throw error
      default: continue
      }
    }
    throw CancellationError()
  }

  /// Until this is called, connections are dropped at once.
  func forward(to port: Int) {
    state.withLock { $0.daemon = NWEndpoint.Port(rawValue: UInt16(port)) }
  }

  func dropConnections() {
    let links = state.withLock { state in
      defer { state.links = [] }
      return state.links
    }
    for link in links {
      link.host.forceCancel()
      link.daemon.forceCancel()
    }
  }

  /// Keeps the current connections open, but passes nothing more on until one side closes its own.
  func silenceConnections() {
    state.withLock { $0.links }.forEach { $0.silence() }
  }

  private func accept(_ host: NWConnection) {
    guard let port = state.withLock({ $0.daemon }) else { return host.forceCancel() }
    let daemon = NWConnection(host: "127.0.0.1", port: port, using: .tcp)
    let link = Link(host: host, daemon: daemon)
    state.withLock {
      $0.accepted += 1
      $0.links.append(link)
    }
    for connection in [host, daemon] { connection.start(queue: queue) }
    link.pass(from: host, to: daemon)
    link.pass(from: daemon, to: host)
  }
}
