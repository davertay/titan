import DaemonClient
import Dependencies
import Foundation
import SQLiteData

/// Keeps a copy of the daemon's tables in sync, and reconnects by itself until it is stopped or released.
public final class SyncClient: Sendable {
  public typealias Connect = @Sendable () async throws -> DaemonClient

  private let copy: SyncedCopy
  private let observedState: ObservedValue<SyncState>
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
    self.copy = copy
    observedState = ObservedValue(SyncState(connection: .disconnected(since: date.now, reason: .notConnectedYet)))
    let loop = SyncLoop(copy: copy, state: observedState, connect: connect, clock: clock, date: date)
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

  /// Returns once the connection is closed and the copy no longer changes. A stopped client can't be started again.
  public func stop() async {
    syncing.cancel()
    await syncing.value
  }
}
