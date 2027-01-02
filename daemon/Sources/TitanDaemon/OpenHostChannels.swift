import NIOCore
import ServiceLifecycle
import Synchronization

/// Holds up a restart until the hosts' connections have closed. The server closes any that are left normally, which would tell
/// their hosts to exit.
final class OpenHostChannels: Service {
  static let waitLimit = TimeAmount.seconds(3)

  private struct State {
    var channels: [ObjectIdentifier: any Channel] = [:]
    var isRestarting = false
    var isStopping = false
  }

  private let state = Mutex(State())

  /// Returns `false` once a restart is about to stop the server. The host must then be refused, but in a way that lets it redial.
  func add(_ channel: any Channel) -> Bool {
    let id = ObjectIdentifier(channel)
    let isAdded = state.withLock { state in
      if !state.isStopping { state.channels[id] = channel }
      return !state.isStopping
    }
    if isAdded {
      channel.closeFuture.whenComplete { [weak self] _ in
        self?.state.withLock { $0.channels[id] = nil }
      }
    }
    return isAdded
  }

  /// Without this, the coming shutdown waits for nothing.
  func prepareToRestart() {
    state.withLock { $0.isRestarting = true }
  }

  func run() async {
    do { try await gracefulShutdown() } catch { return }
    let channels = state.withLock { state -> [any Channel] in
      guard state.isRestarting else { return [] }
      state.isStopping = true
      return Array(state.channels.values)
    }
    for channel in channels {
      // A host that doesn't answer the close, or never registered, sees a lost connection and redials.
      channel.eventLoop.scheduleTask(in: Self.waitLimit) { channel.close(promise: nil) }
    }
    for channel in channels { try? await channel.closeFuture.get() }
  }
}
