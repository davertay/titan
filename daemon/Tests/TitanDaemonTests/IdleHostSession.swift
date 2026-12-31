@testable import TitanDaemon

/// A session that waits for its host.
func idleHostSession(id: String = "s1") -> HostSession {
  HostSession(id: id, clock: ContinuousClock(), logger: noOpLogger, onEnd: {})
}
