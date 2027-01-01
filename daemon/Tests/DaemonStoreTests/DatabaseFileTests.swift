import Foundation
import Testing

@testable import DaemonStore

@Suite
struct DatabaseFileTests {
  @Test(arguments: [[:], ["TITAN_DATABASE": ""]])
  func defaultsToStandardLocation(environment: [String: String]) {
    let file = DatabaseFile(environment: environment)
    #expect(file == .standard)
    #expect(file.path.hasSuffix("/Library/Application Support/Titan/daemon.sqlite"))
  }

  @Test
  func variableSetsPath() {
    #expect(DatabaseFile(environment: ["TITAN_DATABASE": "/a folder/dev.sqlite"]).path == "/a folder/dev.sqlite")
  }
}
