import HostProtocol

/// What the daemon needs to carry on with a session after a restart.
public struct SavedHostSession: Hashable, Sendable {
  public let id: String
  public let tokenHash: HostTokenHash
  /// Oldest first.
  public let unfinishedCommands: [DaemonMessage.Command]
  /// The `seq` of the last saved event, or 0 if there is none.
  public let lastSeq: Int

  public init(id: String, tokenHash: HostTokenHash, unfinishedCommands: [DaemonMessage.Command], lastSeq: Int) {
    self.id = id
    self.tokenHash = tokenHash
    self.unfinishedCommands = unfinishedCommands
    self.lastSeq = lastSeq
  }
}
