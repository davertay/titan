import CustomDump
import Testing

@testable import TitanDaemon

@Suite
struct HostTokenTests {
  @Test
  func tokenIdentifiesItsSessionUntilRevoked() {
    let store = InMemoryHostTokenStore()
    let otherToken = HostToken(rawValue: "other-token")!
    let (first, second) = (idleHostSession(id: "s1"), idleHostSession(id: "s2"))
    #expect(store.session(for: testHostToken) == nil)
    store.add(testHostToken.hash, for: first)
    store.add(otherToken.hash, for: second)
    #expect(store.session(for: testHostToken) === first)
    #expect(store.session(for: otherToken) === second)
    #expect(store.session(for: HostToken(rawValue: "host-toke")!) == nil)

    store.revoke(testHostToken.hash)
    #expect(store.session(for: testHostToken) == nil)
    #expect(store.session(for: otherToken) === second)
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
