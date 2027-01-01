import ClientProtocol
import DaemonEvents
import DaemonStore
import Foundation
import SQLiteData
import Testing

@testable import TitanDaemon

@Suite
struct DuplicateNameTests {
  @Test
  func twoEventsStopDaemon() throws {
    let error = #expect(throws: EventLogError.self) { try makeDaemon(eventTypes: [FirstEvent.self, SecondEvent.self]) }
    #expect(error == .duplicateName("test.same"))
    #expect(error?.localizedDescription.contains("test.same") == true)
  }

  @Test
  func twoCommandsStopDaemon() throws {
    let error = #expect(throws: CommandRunnerSetupError.self) {
      try makeDaemon(commandHandlers: [Handler<FirstCommand>(), Handler<SecondCommand>()])
    }
    #expect(error == .duplicateName("test.same"))
    #expect(error?.localizedDescription.contains("test.same") == true)
  }

  private func makeDaemon(
    eventTypes: [any DaemonEvent.Type] = [],
    commandHandlers: [any CommandHandler] = []
  ) throws {
    let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    defer { try? FileManager.default.removeItem(at: folder) }
    let database = try DaemonDatabase(file: DatabaseFile(url: folder.appending(path: "daemon.sqlite")))
    defer { try? database.close() }
    _ = try Daemon(
      settings: ConnectionSettings(port: 0, token: testToken),
      database: database,
      eventTypes: eventTypes,
      commandHandlers: commandHandlers,
      hostTokens: InMemoryHostTokenStore(),
      launcher: FakeSessionLauncher(),
      logger: noOpLogger,
      onRunning: { _ in }
    )
  }
}

private struct FirstEvent: DaemonEvent {
  static let name = "test.same"
  func apply(to db: Database) throws {}
}

private struct SecondEvent: DaemonEvent {
  static let name = "test.same"
  func apply(to db: Database) throws {}
}

private struct Empty: Codable, Sendable {}

private struct FirstCommand: DaemonCommand {
  typealias Result = Empty
  static let name = "test.same"
}

private struct SecondCommand: DaemonCommand {
  typealias Result = Empty
  static let name = "test.same"
}

private struct Handler<Command: DaemonCommand>: CommandHandler where Command.Result == Empty {
  func handle(_ command: Command, in transaction: EventTransaction) throws -> Empty { Empty() }
}
