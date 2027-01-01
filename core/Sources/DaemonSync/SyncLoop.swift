import DaemonClient
import Dependencies
import Foundation
import os

/// Connects and syncs, again and again, until its task is cancelled. After an event that can't be applied, it only connects.
struct SyncLoop: Sendable {
  static let shortestWait = Duration.milliseconds(250)
  static let longestWait = Duration.seconds(5)

  let copy: SyncedCopy
  let state: ObservedValue<SyncState>
  /// Has a value whenever the state is connected.
  let connection: ObservedValue<OpenConnection?>
  /// The sequence number of the copy's last event. Up to date whenever there is a connection, and finished once syncing has stopped.
  let lastCopiedEvent: ObservedValue<Int>
  let connect: SyncClient.Connect
  let clock: any Clock<Duration>
  let date: DateGenerator

  func run() async {
    var wait = Self.shortestWait
    var stuckAfter: Int?
    while !Task.isCancelled {
      do {
        try await useOneConnection()
      } catch {
        guard !Task.isCancelled else { break }
        if state.value.connection == .connected {
          // If the daemon keeps leaving out the same event, connecting to it again doesn't count as a success.
          let lastEvent = error is SyncedCopyError ? (try? await copy.position)?.sequence ?? 0 : nil
          if lastEvent == nil || lastEvent != stuckAfter { wait = Self.shortestWait }
          stuckAfter = lastEvent
        }
        disconnected(DisconnectionReason(error))
        try? await clock.sleep(for: wait)
        wait = min(wait * 2, Self.longestWait)
      }
    }
    disconnected(.stopped)
    state.finish()
    connection.finish()
    lastCopiedEvent.finish()
  }

  /// Returns only by throwing.
  private func useOneConnection() async throws {
    let client = try await connect()
    do {
      if state.value.unappliedEvent == nil {
        try await syncUntilUnappliedEvent(with: client)
      } else {
        _ = try await client.status()
        connected(client)
      }
      throw try await client.waitUntilClosed()
    } catch {
      connection.set(nil)
      await client.close()
      throw error
    }
  }

  private func syncUntilUnappliedEvent(with client: DaemonClient) async throws {
    do {
      try await copy.sync(
        with: client,
        onFollowing: { start in
          lastCopiedEvent.set(start)
          connected(client)
        },
        onCopied: { lastCopiedEvent.set($0) }
      )
    } catch let event as UnappliedEvent {
      var stopped = state.value
      stopped.unappliedEvent = event
      state.set(stopped)
      lastCopiedEvent.finish()
    }
  }

  private func connected(_ client: DaemonClient) {
    connection.set(OpenConnection(client: client))
    Self.logger.notice("Connected to the daemon")
    setConnection(.connected)
  }

  private func disconnected(_ reason: DisconnectionReason) {
    let since: Date
    switch state.value.connection {
    case .connected: since = date.now
    case .disconnected(_, reason): return
    case .disconnected(let earlier, _): since = earlier
    }
    Self.logger.notice("Not connected to the daemon: \(reason.description, privacy: .public)")
    setConnection(.disconnected(since: since, reason: reason))
  }

  private func setConnection(_ connection: ConnectionState) {
    var changed = state.value
    changed.connection = connection
    state.set(changed)
  }

  private static let logger = Logger(subsystem: "com.handinclaw.titan", category: "DaemonSync")
}
