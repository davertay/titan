struct UnavailableSessionLauncher: AgentSessionLaunching {
  let error: any Error

  func start() async throws -> any AgentSession {
    throw error
  }
}
