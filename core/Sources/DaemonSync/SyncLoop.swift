import DaemonClient
import Dependencies
import Foundation
import os

/// Connects and syncs, again and again, until its task is cancelled. After an event that can't be applied, it only connects.
struct SyncLoop: Sendable {
  let copy: SyncedCopy
  let state: ObservedValue<SyncState>
  /// Set before the state becomes connected, and cleared before it becomes disconnected. While a connection closes, this is
  /// already `nil` but the state can still be connected.
  let connection: ObservedValue<OpenConnection?>
  /// The sequence number of the copy's last event. Up to date whenever there is a connection, and finished once syncing has stopped.
  let lastCopiedEvent: ObservedValue<Int>
  let connect: SyncClient.Connect
  let clock: any Clock<Duration>
  let date: DateGenerator

  func run() async {
    var wait = ReconnectWait()
    while !Task.isCancelled {
      do {
        try await useOneConnection()
      } catch {
        guard !Task.isCancelled else { break }
        if state.value.connection == .connected { await wait.connectionEnded(connectionEnd(for: error)) }
        disconnected(DisconnectionReason(error))
        try? await clock.sleep(for: wait.next())
      }
    }
    disconnected(.stopped)
    state.finish()
    connection.finish()
    lastCopiedEvent.finish()
  }

  private func connectionEnd(for error: any Error) async -> ReconnectWait.ConnectionEnd {
    guard error is SyncedCopyError else { return .dropped }
    let position = try? await copy.position
    return .stuck(after: position?.sequence ?? 0)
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
