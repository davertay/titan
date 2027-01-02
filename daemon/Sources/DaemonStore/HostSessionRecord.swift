import SQLiteData

/// A session that a client can use, until it ends. Private to the daemon, like `HostEventRecord`.
@Table("hostSessions")
struct HostSessionRecord: Hashable, Sendable {
  @Column(primaryKey: true)
  let sessionID: String
  /// Never the token itself.
  var tokenHash: String
  /// The `seq` of the last saved event, or 0 if there is none. It stays when old events are deleted.
  var lastSeq: Int
}
