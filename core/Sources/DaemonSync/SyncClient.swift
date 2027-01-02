import ClientProtocol
import DaemonClient
import DaemonEvents
import Dependencies
import Foundation
import SQLiteData

/// Keeps a copy of the daemon's tables in sync, and reconnects by itself until it is stopped or released.
public final class SyncClient: Sendable {
  public typealias Connect = @Sendable () async throws -> DaemonClient

  private let copy: SyncedCopy
  private let observedState: ObservedValue<SyncState>
  private let connection = ObservedValue<OpenConnection?>(nil)
  private let commands: CommandSender
  private let uuid: UUIDGenerator
  private let syncing: Task<Void, Never>

  /// Opens the copy, creating it if there is no file, and starts connecting. The daemon doesn't have to be running.
  ///
  /// The folder must exist. Only one client can use a file at a time.
  /// Throws `SyncedCopyError.notACopy`, and leaves the file's tables as they are, if it is some other database.
  ///
  /// - Parameter connect: Opens each connection. Must read the settings every time, so that a corrected token is picked up.
  public convenience init(file: URL, connect: @escaping Connect = { try await DaemonClient.connect() }) throws {
    self.init(copy: try SyncedCopy(file: file), connect: connect)
  }

  init(copy: SyncedCopy, connect: @escaping Connect) {
    @Dependency(\.continuousClock)
    var clock
    @Dependency(\.date)
    var date
    @Dependency(\.uuid)
    var uuid
    self.uuid = uuid
    self.copy = copy
    observedState = ObservedValue(SyncState(connection: .disconnected(since: date.now, reason: .notConnectedYet)))
    let lastCopiedEvent = ObservedValue(0)
    commands = CommandSender(connection: connection, lastCopiedEvent: lastCopiedEvent, clock: clock)
    let loop = SyncLoop(
      copy: copy,
      state: observedState,
      connection: connection,
      lastCopiedEvent: lastCopiedEvent,
      connect: connect,
      clock: clock,
      date: date
    )
    syncing = Task { await loop.run() }
  }

  deinit {
    syncing.cancel()
  }

  /// For querying and observing the copy. Only the daemon's events change it.
  public var database: any DatabaseReader { copy.database }

  public var state: SyncState { observedState.value }

  /// The state now, then the latest one after each change. Ends once the client has stopped.
  public var states: AsyncStream<SyncState> { observedState.values() }

  /// Sends a feature's command, which the daemon runs at most once. Waits for a connection if there is none, and sends the command
  /// again if the connection drops before the answer.
  ///
  /// Throws a `CommandError` if there is no answer within 20 seconds, or the client stops first. Throws
  /// `DaemonClientError.refused` if the daemon refuses the command.
  ///
  /// When this returns, the copy already has the command's changes. The exceptions are when syncing has stopped, the copy doesn't
  /// catch up within the same 20 seconds, or the caller is cancelled. It still returns the result then, because the command has run.
  public func send<Command: DaemonCommand>(_ command: Command) async throws -> CommandAccepted<Command.Result> {
    try await commands.send(command, id: uuid())
  }

  /// Returns the new session's ID. Never sent twice, because the daemon would start another session.
  ///
  /// Throws `CommandError.neverSent` at once if there is no connection, or `DaemonClientError.disconnected` as soon as it drops.
  /// The session may have started in that case.
  public func startSession() async throws -> String {
    try await openClient.startSession()
  }

  /// Streams the reply's text as it arrives, for as long as the turn takes. Never sent twice, because the daemon would run it again.
  ///
  /// Throws `CommandError.neverSent` at once if there is no connection. The stream throws if the turn fails, or
  /// `DaemonClientError.disconnected` as soon as the connection drops. The turn may carry on in the daemon in that case.
  public func sendPrompt(_ text: String, sessionID: String) async throws -> some AsyncSequence<String, any Error> & Sendable {
    try await openClient.sendPrompt(text, sessionID: sessionID)
  }

  private var openClient: DaemonClient {
    get throws {
      guard let client = connection.value?.client else { throw CommandError.neverSent }
      return client
    }
  }

  /// Returns once the connection is closed and the copy no longer changes. A stopped client can't be started again.
  public func stop() async {
    syncing.cancel()
    await syncing.value
  }
}
