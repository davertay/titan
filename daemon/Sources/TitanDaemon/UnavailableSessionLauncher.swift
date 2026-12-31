struct UnavailableSessionLauncher: AgentSessionLaunching {
  let error: any Error

  func start(onCreate: @Sendable (any AgentSession) async throws -> Void) async throws -> any AgentSession {
    throw error
  }
}
