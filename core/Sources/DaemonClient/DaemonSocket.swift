import ClientProtocol

protocol DaemonSocket: Sendable {
  func send(_ text: String) async throws
  /// Throws once the connection has ended.
  func receive() async throws -> String
  /// Ends the connection, and any `receive()` that is waiting.
  func close()
}

/// Opens a socket, or throws a `DaemonClientError` that says why it couldn't.
typealias DaemonConnector = @Sendable (ConnectionSettings) async throws -> any DaemonSocket
