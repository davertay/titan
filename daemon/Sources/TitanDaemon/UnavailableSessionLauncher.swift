import Foundation

struct UnavailableSessionLauncher: AgentSessionLaunching {
  func start() async throws -> any AgentSession {
    throw LaunchingUnavailable()
  }

  private struct LaunchingUnavailable: LocalizedError {
    var errorDescription: String? { "This version of the daemon can't launch hosts." }
  }
}
