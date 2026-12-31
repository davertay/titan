import Synchronization

/// The port the server is bound to, which differs from the configured one if that is 0. `nil` until the server is running.
final class ListeningPort: Sendable {
  private let port = Mutex<Int?>(nil)

  var value: Int? { port.withLock { $0 } }

  func set(_ value: Int) {
    port.withLock { $0 = value }
  }
}
