import ClientProtocol

/// An open WebSocket to the daemon.
public protocol DaemonSocket: Sendable {
  func send(_ text: String) async throws
  /// Waits for the next text frame. Throws once the connection has ended.
  func receive() async throws -> String
  /// Ends the connection, and any `receive()` that is waiting.
  func close()
}

/// Opens a socket, or throws a `DaemonClientError` that says why it couldn't.
public typealias DaemonConnector = @Sendable (ConnectionSettings) async throws -> any DaemonSocket
