import Foundation
import SQLiteData

/// A saved event. Changes are sent to clients from these, and the daemon's own state is never worked out from them.
@Table("events")
struct EventRecord: Hashable, Sendable {
  @Column(primaryKey: true)
  let sequence: Int
  var name: String
  var payload: String
  var createdAt: Date
}
