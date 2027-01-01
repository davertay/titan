import Dependencies
import Foundation
import os

/// Connects and syncs, again and again, until its task is cancelled.
struct SyncLoop: Sendable {
  static let shortestWait = Duration.milliseconds(250)
  static let longestWait = Duration.seconds(5)

  let copy: SyncedCopy
  let state: ObservedValue<ConnectionState>
  let connect: SyncClient.Connect
  let clock: any Clock<Duration>
  let date: DateGenerator

  func run() async {
    var wait = Self.shortestWait
    var stuckAfter: Int?
    while !Task.isCancelled {
      do {
        try await syncOnce()
      } catch {
        guard !Task.isCancelled else { break }
        if state.value == .connected {
          // If the daemon keeps sending an event that the copy can't take, connecting to it again doesn't count as a success.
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
  }

  private func syncOnce() async throws {
    let client = try await connect()
    do {
      try await copy.sync(with: client) {
        Self.logger.notice("Connected to the daemon")
        state.set(.connected)
      }
    } catch {
      await client.close()
      throw error
    }
  }

  private func disconnected(_ reason: DisconnectionReason) {
    let since: Date
    switch state.value {
    case .connected: since = date.now
    case .disconnected(_, reason): return
    case .disconnected(let earlier, _): since = earlier
    }
    Self.logger.notice("Not connected to the daemon: \(reason.description, privacy: .public)")
    state.set(.disconnected(since: since, reason: reason))
  }

  private static let logger = Logger(subsystem: "com.handinclaw.titan", category: "DaemonSync")
}
