import ClientProtocol
import DaemonEvents
import DaemonStore
import Foundation
import SQLiteData
import Testing

@testable import TitanDaemon

@Suite
struct EventTypesTests {
  @Test
  func duplicateNameStopsDaemon() throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try DaemonDatabase(file: DatabaseFile(url: folder.appending(path: "daemon.sqlite")))
    let error = #expect(throws: EventLogError.self) {
      try Daemon(
        settings: ConnectionSettings(port: 0, token: testToken),
        database: database,
        eventTypes: [First.self, Second.self],
        hostTokens: InMemoryHostTokenStore(),
        launcher: FakeSessionLauncher(),
        logger: noOpLogger,
        onRunning: { _ in }
      )
    }
    #expect(error == .duplicateName("test.same"))
    #expect(error?.localizedDescription.contains("test.same") == true)
    try database.close()
  }
}

private struct First: DaemonEvent {
  static let name = "test.same"
  func apply(to db: Database) throws {}
}

private struct Second: DaemonEvent {
  static let name = "test.same"
  func apply(to db: Database) throws {}
}
