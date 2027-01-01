public struct SyncState: Hashable, Sendable {
  public var connection: ConnectionState
  /// The event that syncing stopped at, if it has. The copy stays at the event before it until a new client opens the file.
  ///
  /// The connection carries on without it, so requests still work.
  public var unappliedEvent: UnappliedEvent?
}
