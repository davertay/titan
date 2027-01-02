import SQLiteData

/// A command for a host that has no saved final event yet. Private to the daemon, like `HostEventRecord`.
@Table("hostCommands")
struct HostCommandRecord: Hashable, Sendable {
  /// Orders the commands from oldest to newest.
  @Column(primaryKey: true)
  let position: Int
  let sessionID: String
  let commandID: String
  /// A `HostCommand` as JSON.
  var content: String
}
