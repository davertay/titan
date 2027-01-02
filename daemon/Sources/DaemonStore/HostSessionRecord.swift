import SQLiteData

/// A session that a client can use, until it ends. Private to the daemon, like `HostEventRecord`.
@Table("hostSessions")
struct HostSessionRecord: Hashable, Sendable {
  @Column(primaryKey: true)
  let sessionID: String
  /// Never the token itself.
  var tokenHash: String
}
