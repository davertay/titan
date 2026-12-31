import CustomDump
import Logging
import Testing

@testable import TitanDaemon

@Suite
struct HostTokenTests {
  @Test
  func tokenIdentifiesItsSessionUntilRevoked() {
    let store = InMemoryHostTokenStore()
    let (first, second) = (idleHostSession(id: "s1"), idleHostSession(id: "s2"))
    #expect(store.session(for: "host-token") == nil)
    store.add(testHostToken, for: first)
    store.add(HostToken(rawValue: "other-token")!, for: second)
    #expect(store.session(for: "host-token") === first)
    #expect(store.session(for: "other-token") === second)
    #expect(store.session(for: "host-toke") == nil)
    #expect(store.session(for: "") == nil)

    store.revoke(testHostToken)
    #expect(store.session(for: "host-token") == nil)
    #expect(store.session(for: "other-token") === second)
  }

  @Test
  func randomTokensDiffer() {
    #expect(HostToken.random() != HostToken.random())
  }

  @Test
  func tokenIsNeverPrinted() {
    var printed = "\(testHostToken) \(String(reflecting: testHostToken))"
    dump(testHostToken, to: &printed)
    customDump(testHostToken, to: &printed)
    customDump(HostCredentials(sessionID: "s1", token: testHostToken), to: &printed)
    #expect(!printed.contains(testHostToken.rawValue))
  }
}

/// A session that waits for its host.
func idleHostSession(id: String = "s1") -> HostSession {
  HostSession(id: id, clock: ContinuousClock(), logger: Logger(label: "test") { _ in SwiftLogNoOpLogHandler() }, onEnd: {})
}
