import SQLiteData

/// An event exactly as a host sent it. Private to the daemon: never add this table to the event log or to what clients sync.
@Table("hostEvents")
struct HostEventRecord: Hashable, Sendable {
  let sessionID: String
  /// The host's own number for the event, which counts from 1 in each session.
  let seq: Int
  var commandID: String
  /// A `HostEvent` as JSON.
  var content: String
}
