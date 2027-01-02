import SQLiteData

/// The one row that says which history of events this database holds.
@Table("logIdentity")
struct LogIdentity: Hashable, Sendable {
  @Column(primaryKey: true)
  let id: String
}
