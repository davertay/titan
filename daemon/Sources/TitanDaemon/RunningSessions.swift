import ServiceLifecycle

/// Holds every session from before its launch until its host is gone. When the daemon stops, ends them all or leaves them to the
/// next daemon.
actor RunningSessions: Service {
  static let shutdownReason = "The daemon is shutting down."

  private let launcher: any AgentSessionLaunching
  private var sessions: [String: any AgentSession]
  private var isStopping = false
  private var isRestarting = false

  /// - Parameter restored: Sessions that an earlier daemon started.
  init(launcher: any AgentSessionLaunching, restored: [any AgentSession] = []) {
    self.launcher = launcher
    sessions = Dictionary(uniqueKeysWithValues: restored.map { ($0.id, $0) })
  }

  func start() async throws -> any AgentSession {
    try await launcher.start { try await self.add($0) }
  }

  func session(id: String) -> (any AgentSession)? {
    sessions[id]
  }

  /// Makes the coming shutdown leave the sessions to the next daemon.
  func prepareToRestart() {
    isRestarting = true
  }

  func run() async {
    sessions.values.forEach(removeOnceEnded)
    // Cancelled if the server fails, such as when its port is in use. The next daemon can still restore the sessions.
    do { try await gracefulShutdown() } catch { return }
    isStopping = true
    await withDiscardingTaskGroup { group in
      for session in sessions.values {
        group.addTask { [isRestarting] in
          if isRestarting { return await session.leave(reason: Self.shutdownReason) }
          await session.end(reason: Self.shutdownReason)
          await session.waitUntilEnded()
        }
      }
    }
  }

  private func add(_ session: any AgentSession) throws {
    if isStopping { throw AgentSessionError.startFailed(reason: Self.shutdownReason) }
    sessions[session.id] = session
    removeOnceEnded(session)
  }

  private func removeOnceEnded(_ session: any AgentSession) {
    Task {
      await session.waitUntilEnded()
      sessions[session.id] = nil
    }
  }
}
