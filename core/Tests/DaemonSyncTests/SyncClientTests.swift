import ClientProtocol
import CustomDump
import DaemonEvents
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import DaemonClient
@testable import DaemonSync

@Suite(.timeLimit(.minutes(1)))
final class SyncClientTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let daemon = FakeDaemon()
  private let clock = StepClock()
  private let now = LockIsolated(Date(timeIntervalSince1970: 0))

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func waitsGrowAndStartShortAgainAfterConnecting() async throws {
    daemon.setFailure(.unreachable(port: 1))
    let client = try makeClient()
    for milliseconds in [250, 500, 1000, 2000, 4000, 5000, 5000] {
      #expect(try await clock.endWait() == .milliseconds(milliseconds))
    }
    try await clock.waitForSleep()
    #expect(daemon.attempts == 8)

    daemon.setFailure(nil)
    try await clock.endWait()
    try await wait(for: .connected, in: client)
    daemon.dropConnections()
    #expect(try await clock.endWait() == .milliseconds(250))
    try await wait(for: .connected, in: client)
  }

  @Test
  func stateKeepsTimeOfLossUntilConnected() async throws {
    daemon.setFailure(.unreachable(port: 1))
    let client = try makeClient()
    setTime(10)
    try await wait(for: disconnected(since: 0, .connection(.unreachable(port: 1))), in: client)
    daemon.setFailure(nil)
    try await clock.endWait()
    try await wait(for: .connected, in: client)

    setTime(20)
    daemon.dropConnections()
    try await wait(for: disconnected(since: 20, .connection(.disconnected)), in: client)
    setTime(30)
    daemon.setFailure(.tokenRefused)
    try await clock.endWait()
    try await wait(for: disconnected(since: 20, .connection(.tokenRefused)), in: client)
    daemon.setFailure(nil)
    try await clock.endWait()
    try await wait(for: .connected, in: client)

    setTime(40)
    daemon.dropConnections()
    try await wait(for: disconnected(since: 40, .connection(.disconnected)), in: client)
  }

  @Test
  func subscribesAgainFromSavedPositionAfterMissingEvent() async throws {
    daemon.setLog([added(1), added(3)])
    let client = try makeClient()
    try await wait(for: disconnected(since: 0, .copy(.missingEvents(after: 1, before: 3))), in: client)
    #expect(try await notes(in: client) == [1])
    #expect(daemon.openConnections == 0)
    daemon.setLog([added(1), added(2), added(3)])
    try await clock.endWait()
    while try await notes(in: client) != [1, 2, 3] { try await Task.sleep(for: .milliseconds(1)) }
    expectNoDifference(daemon.subscriptions, [nil, LogPosition(logID: "log", sequence: 1)])
    #expect(client.state == .connected)
  }

  @Test
  func waitsKeepGrowingWhileSameEventIsMissing() async throws {
    daemon.setLog([added(1), added(3)])
    let client = try makeClient()
    for milliseconds in [250, 500, 1000] {
      #expect(try await clock.endWait() == .milliseconds(milliseconds))
    }
    try await clock.waitForSleep()
    daemon.setLog([added(1), added(2), added(4)])
    try await clock.endWait()
    #expect(try await clock.endWait() == .milliseconds(250))
    await client.stop()
  }

  @Test
  func picksUpCorrectedToken() async throws {
    let tokenFile = ClientTokenFile(url: folder.appending(path: "client-token"))
    let client = try makeClient(tokenFile: tokenFile)
    try await wait(for: disconnected(since: 0, .connection(.missingToken(path: tokenFile.path))), in: client)
    try Data().write(to: tokenFile.url)
    try await clock.endWait()
    try await wait(for: disconnected(since: 0, .tokenFile(.empty(path: tokenFile.path))), in: client)
    try Data("wrong-token".utf8).write(to: tokenFile.url)
    try await clock.endWait()
    try await wait(for: disconnected(since: 0, .connection(.tokenRefused)), in: client)
    #expect(!String(customDumping: client.state).contains("wrong-token"))
    #expect(!"\(client.state)".contains("wrong-token"))
    try Data("secret-token".utf8).write(to: tokenFile.url)
    try await clock.endWait()
    try await wait(for: .connected, in: client)
  }

  @Test
  func stoppingClosesConnection() async throws {
    let client = try makeClient()
    try await wait(for: .connected, in: client)
    let states = client.states
    setTime(10)
    await client.stop()
    #expect(daemon.openConnections == 0)
    let stopped = disconnected(since: 10, .stopped)
    let observed = await states.reduce(into: []) { $0.append($1) }
    let observedLater = await client.states.reduce(into: []) { $0.append($1) }
    #expect(observed.last == stopped)
    #expect(observedLater == [stopped])
  }

  @Test
  func stoppingEndsAttempts() async throws {
    daemon.setFailure(.unreachable(port: 1))
    let client = try makeClient()
    try await clock.waitForSleep()
    await client.stop()
    #expect(client.state == disconnected(since: 0, .stopped))
    #expect(daemon.attempts == 1)
  }

  @Test
  func stoppingEndsAttemptInProgress() async throws {
    let connecting = LockIsolated(false)
    let client = try makeClient {
      connecting.setValue(true)
      try await Task.sleep(for: .seconds(3600))
      throw DaemonClientError.disconnected
    }
    while !connecting.value { try await Task.sleep(for: .milliseconds(1)) }
    await client.stop()
    #expect(client.state == disconnected(since: 0, .stopped))
  }

  @Test
  func releasingClientClosesConnection() async throws {
    var client: SyncClient? = try makeClient()
    let states = try #require(client).states
    #expect(await states.contains(.connected))
    client = nil
    #expect(await states.contains(disconnected(since: 0, .stopped)))
    #expect(daemon.openConnections == 0)
  }

  private func makeClient(tokenFile: ClientTokenFile? = nil) throws -> SyncClient {
    try makeClient { [daemon] in
      let settings =
        try tokenFile.map { try ConnectionSettings.forClient(environment: [:], tokenFile: $0) }
        ?? ConnectionSettings(token: ClientToken(rawValue: "secret-token")!)
      return try await DaemonClient(settings: settings) { try daemon.connect($0) }
    }
  }

  private func makeClient(connect: @escaping SyncClient.Connect) throws -> SyncClient {
    let copy = try SyncedCopy(file: folder.appending(path: "copy.sqlite"), eventTypes: [NoteAdded.self]) {
      $0.registerMigration("Create 'notes' table") { try $0.execute(sql: "CREATE TABLE notes (id INTEGER PRIMARY KEY) STRICT") }
    }
    return withDependencies {
      $0.continuousClock = clock
      $0.date = DateGenerator { [now] in now.value }
      $0.uuid = .incrementing
    } operation: {
      SyncClient(copy: copy, connect: connect)
    }
  }

  private func setTime(_ seconds: TimeInterval) {
    now.setValue(Date(timeIntervalSince1970: seconds))
  }

  private func disconnected(since seconds: TimeInterval, _ reason: DisconnectionReason) -> ConnectionState {
    .disconnected(since: Date(timeIntervalSince1970: seconds), reason: reason)
  }

  /// Runs until the suite's time limit if the client never has the state.
  private func wait(for state: ConnectionState, in client: SyncClient) async throws {
    for await current in client.states where current == state { return }
    Issue.record("The client stopped as \(client.state)")
  }

  private func notes(in client: SyncClient) async throws -> [Int] {
    try await client.database.read { try Int.fetchAll($0, sql: "SELECT id FROM notes ORDER BY id") }
  }
}

private func added(_ id: Int) -> LoggedEvent {
  LoggedEvent(sequence: id, name: NoteAdded.name, payload: #"{"id":\#(id)}"#)
}

private struct NoteAdded: DaemonEvent {
  static let name = "note.added"
  var id: Int

  func apply(to db: Database) throws {
    try db.execute(sql: "INSERT INTO notes (id) VALUES (?)", arguments: [id])
  }
}
