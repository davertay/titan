import Logging

@testable import TitanDaemon

/// A session that waits for its host.
func idleHostSession(id: String = "s1", logger: Logger = noOpLogger) -> HostSession {
  HostSession(id: id, tokenHash: testHostToken.hash, store: TestHostMessageStore(), clock: ContinuousClock(), uuid: .incrementing, logger: logger, onEnd: {})
}
