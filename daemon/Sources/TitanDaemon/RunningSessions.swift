import ServiceLifecycle

/// Holds only sessions that are running or whose host is being stopped, and ends them when the daemon stops.
actor RunningSessions: Service {
  private let launcher: any AgentSessionLaunching
  private var sessions: [String: any AgentSession] = [:]

  init(launcher: any AgentSessionLaunching) {
    self.launcher = launcher
  }

  func start() async throws -> any AgentSession {
    let session = try await launcher.start()
    sessions[session.id] = session
    Task {
      await session.waitUntilEnded()
      sessions[session.id] = nil
    }
    return session
  }

  func session(id: String) -> (any AgentSession)? {
    sessions[id]
  }

  func run() async {
    try? await gracefulShutdown()
    await withDiscardingTaskGroup { group in
      for session in sessions.values {
        group.addTask { await session.end() }
      }
    }
  }
}
