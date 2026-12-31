import ServiceLifecycle

/// Holds every session from before its launch until its host is gone, and ends them all when the daemon stops.
actor RunningSessions: Service {
  static let shutdownReason = "The daemon is shutting down."

  private let launcher: any AgentSessionLaunching
  private var sessions: [String: any AgentSession] = [:]
  private var isStopping = false

  init(launcher: any AgentSessionLaunching) {
    self.launcher = launcher
  }

  func start() async throws -> any AgentSession {
    try await launcher.start { try await self.add($0) }
  }

  func session(id: String) -> (any AgentSession)? {
    sessions[id]
  }

  func run() async {
    try? await gracefulShutdown()
    isStopping = true
    let ending = Array(sessions.values)
    for session in ending { await session.end(reason: Self.shutdownReason) }
    for session in ending { await session.waitUntilEnded() }
  }

  private func add(_ session: any AgentSession) throws {
    if isStopping { throw AgentSessionError.startFailed(reason: Self.shutdownReason) }
    sessions[session.id] = session
    Task {
      await session.waitUntilEnded()
      sessions[session.id] = nil
    }
  }
}
