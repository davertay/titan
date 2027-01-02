import DaemonClient

/// The connection that commands can use. Equal only to itself, so that observers see each new connection.
struct OpenConnection: Equatable, Sendable {
  let client: DaemonClient

  static func == (lhs: Self, rhs: Self) -> Bool { lhs.client === rhs.client }
}
