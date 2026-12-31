import CustomDump
import Testing

@testable import TitanDaemon

@Suite
struct HostTokenTests {
  @Test
  func storeAcceptsOnlyTokensAddedToIt() {
    let store = InMemoryHostTokenStore()
    #expect(!store.isAuthorized("host-token"))
    store.add(testHostToken)
    store.add(HostToken(rawValue: "other-token")!)
    #expect(store.isAuthorized("host-token"))
    #expect(store.isAuthorized("other-token"))
    #expect(!store.isAuthorized("host-toke"))
    #expect(!store.isAuthorized(""))
  }

  @Test
  func tokenIsNeverPrinted() {
    var printed = "\(testHostToken) \(String(reflecting: testHostToken))"
    dump(testHostToken, to: &printed)
    customDump(testHostToken, to: &printed)
    #expect(!printed.contains(testHostToken.rawValue))
  }
}
