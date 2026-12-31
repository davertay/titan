import ClientProtocol
import CustomDump
import Testing

@Suite
struct ConnectionSettingsTests {
  private let token = ClientToken(rawValue: "secret")!

  @Test
  func readsPortAndToken() throws {
    let settings = try ConnectionSettings(environment: ["TITAN_PORT": "9000", "TITAN_CLIENT_TOKEN": "secret"])
    #expect(settings == ConnectionSettings(port: 9000, token: token))
  }

  @Test(arguments: [[:], ["TITAN_PORT": ""]])
  func portHasDefault(environment: [String: String]) throws {
    let settings = try ConnectionSettings(environment: environment.merging(["TITAN_CLIENT_TOKEN": "secret"]) { $1 })
    #expect(settings.port == 8482)
  }

  @Test(arguments: ["0", "-1", "65536", "http"])
  func refusesInvalidPort(port: String) {
    #expect(throws: ConnectionSettingsError.invalidPort(port)) {
      try ConnectionSettings(environment: ["TITAN_PORT": port, "TITAN_CLIENT_TOKEN": "secret"])
    }
  }

  @Test(arguments: [[:], ["TITAN_CLIENT_TOKEN": ""]])
  func tokenIsRequired(environment: [String: String]) {
    #expect(throws: ConnectionSettingsError.missingToken) { try ConnectionSettings(environment: environment) }
    #expect(ConnectionSettingsError.missingToken.localizedDescription.contains("TITAN_CLIENT_TOKEN"))
  }

  @Test(arguments: ["two words", "line\nbreak", "caf\u{E9}"])
  func refusesTokenThatDoesNotFitInHeader(token: String) {
    #expect(throws: ConnectionSettingsError.invalidToken) {
      try ConnectionSettings(environment: ["TITAN_CLIENT_TOKEN": token])
    }
  }

  @Test
  func tokenMatchesOnlyItself() {
    #expect(token.matches("secret"))
    for candidate in ["", "secre", "secreT", "secret1"] {
      #expect(!token.matches(candidate))
    }
  }

  @Test
  func tokenIsNeverPrinted() {
    let settings = ConnectionSettings(token: token)
    #expect(!"\(settings)".contains("secret"))
    #expect(!String(reflecting: settings).contains("secret"))
    var dumped = ""
    dump(settings, to: &dumped)
    customDump(settings, to: &dumped)
    #expect(!dumped.contains("secret"))
  }
}
