import ClientProtocol
import DaemonClient
import DaemonEvents
import Dependencies
import DependenciesTestSupport
import Foundation
import Testing

@testable import DaemonSync

@Suite(.timeLimit(.minutes(1)))
final class SyncClientCommandTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let daemon = FakeDaemon()
  private let clock = TestClock()

  init() throws {
    try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
  }

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func commandIsSentAgainWithSameIDAfterDroppedConnection() async throws {
    let client = try await makeConnectedClient()
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await daemon.waitForCommands(1)
    daemon.answerCommands(accept)
    daemon.dropConnections()
    try await waitUntilConnected(client)
    #expect(try await sending.value == CommandAccepted(result: "done", lastEvent: 7))
    #expect(daemon.commands.count == 2)
    #expect(daemon.commands[0] == daemon.commands[1])
    #expect(try await client.send(AddNote(text: "hi")).result == "done")
    #expect(daemon.commands[2].id != daemon.commands[0].id)
  }

  @Test
  func commandSentWhileDisconnectedRunsOnceConnected() async throws {
    daemon.setFailure(.unreachable(port: 1))
    daemon.answerCommands(accept)
    let client = try makeClient()
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    await clock.advance(by: .seconds(1))
    #expect(daemon.commands.isEmpty)
    daemon.setFailure(nil)
    try await waitUntilConnected(client)
    #expect(try await sending.value.result == "done")
    #expect(daemon.commands.count == 1)
  }

  @Test
  func commandThatReachesNoConnectionFailsAsNeverSent() async throws {
    let client = try makeClient(connect: connectForever)
    let isFinished = LockIsolated(false)
    let sending = Task {
      defer { isFinished.setValue(true) }
      return try await client.send(AddNote(text: "hi"))
    }
    try await waitForSleep()
    await clock.advance(by: .milliseconds(19_999))
    #expect(!isFinished.value)
    await clock.advance(by: .milliseconds(1))
    await #expect(throws: CommandError.neverSent) { try await sending.value }
  }

  @Test
  func timeLimitCoversAllAttemptsAndLeavesOutcomeUnknown() async throws {
    let client = try await makeConnectedClient()
    let isFinished = LockIsolated(false)
    let sending = Task {
      defer { isFinished.setValue(true) }
      return try await client.send(AddNote(text: "hi"))
    }
    try await waitForSleep()
    try await daemon.waitForCommands(1)
    await clock.advance(by: .seconds(10))
    daemon.dropConnections()
    try await waitUntilConnected(client)
    try await daemon.waitForCommands(2)
    await clock.advance(to: .init(offset: .milliseconds(19_999)))
    #expect(!isFinished.value)
    await clock.advance(by: .milliseconds(1))
    await #expect(throws: CommandError.outcomeUnknown) { try await sending.value }
    #expect(daemon.commands.count == 2)
  }

  @Test
  func outcomeStaysUnknownWhenTimeRunsOutWhileDisconnected() async throws {
    let client = try await makeConnectedClient()
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await waitForSleep()
    try await daemon.waitForCommands(1)
    daemon.setFailure(.unreachable(port: 1))
    daemon.dropConnections()
    await clock.advance(by: .seconds(20))
    await #expect(throws: CommandError.outcomeUnknown) { try await sending.value }
  }

  @Test(arguments: [ErrorCode(rawValue: "tooLoud"), .commandFailed, .unsupported])
  func errorRepliesAreNotRetried(code: ErrorCode) async throws {
    daemon.answerCommands { .error(.init(id: $0.id, code: code, message: "No")) }
    let client = try await makeConnectedClient()
    await #expect(throws: DaemonClientError.refused(code: code, message: "No")) { try await client.send(AddNote(text: "hi")) }
    try await reconnect(client)
    #expect(try await allCommands(from: client).count == 1)
  }

  @Test
  func unreadableResultIsNotRetried() async throws {
    daemon.answerCommands { .reply(.init(id: $0.id, result: .turnCompleted)) }
    let client = try await makeConnectedClient()
    await #expect(throws: DaemonClientError.unexpectedReply) { try await client.send(AddNote(text: "hi")) }
    #expect(daemon.commands.count == 1)
  }

  @Test
  func cancellingEndsWaitForConnection() async throws {
    daemon.setFailure(.unreachable(port: 1))
    let client = try makeClient()
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await waitForSleep()
    sending.cancel()
    await #expect(throws: CancellationError.self) { try await sending.value }
    daemon.setFailure(nil)
    try await waitUntilConnected(client)
    #expect(try await allCommands(from: client).isEmpty)
  }

  @Test
  func cancellingEndsRetries() async throws {
    let client = try await makeConnectedClient()
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await daemon.waitForCommands(1)
    sending.cancel()
    await #expect(throws: CancellationError.self) { try await sending.value }
    try await reconnect(client)
    #expect(try await allCommands(from: client).count == 1)
  }

  @Test
  func stoppingEndsWaitForConnection() async throws {
    let client = try makeClient(connect: connectForever)
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await waitForSleep()
    await client.stop()
    await #expect(throws: CommandError.neverSent) { try await sending.value }
    await #expect(throws: CommandError.neverSent) { try await client.send(AddNote(text: "hi")) }
  }

  @Test
  func stoppingEndsWaitForAnswer() async throws {
    let client = try await makeConnectedClient()
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await daemon.waitForCommands(1)
    await client.stop()
    await #expect(throws: CommandError.outcomeUnknown) { try await sending.value }
    #expect(daemon.commands.count == 1)
  }

  @Test
  func commandsWorkAfterSyncingHasStopped() async throws {
    daemon.setLog([LoggedEvent(sequence: 1, name: "note.later", payload: "{}")])
    daemon.answerCommands(accept)
    let client = try await makeConnectedClient()
    for await state in client.states where state.unappliedEvent != nil { break }
    #expect(try await client.send(AddNote(text: "hi")).result == "done")
    try await reconnect(client)
    #expect(try await client.send(AddNote(text: "hi")).result == "done")
  }

  @Test
  func sessionAndPromptFailAtOnceWithoutConnection() async throws {
    let client = try makeClient(connect: connectForever)
    await #expect(throws: CommandError.neverSent) { try await client.startSession() }
    await #expect(throws: CommandError.neverSent) { _ = try await client.sendPrompt("hi", sessionID: "s1") }
  }

  @Test
  func sessionFailsWhenConnectionDropsAndIsNotSentAgain() async throws {
    let client = try await makeConnectedClient()
    let starting = Task { try await client.startSession() }
    try await daemon.waitForCommands(1)
    daemon.dropConnections()
    await #expect(throws: DaemonClientError.disconnected) { try await starting.value }
    try await waitUntilConnected(client)
    #expect(try await allCommands(from: client) == [.startSession])
  }

  @Test
  func promptFailsWhenConnectionDropsAndIsNotSentAgain() async throws {
    let client = try await makeConnectedClient()
    var reply = try await client.sendPrompt("hi", sessionID: "s1").makeAsyncIterator()
    try await daemon.waitForCommands(1)
    try daemon.send(.update(.init(id: daemon.commands[0].id, text: "one")))
    #expect(try await reply.next() == "one")
    daemon.dropConnections()
    await #expect(throws: DaemonClientError.disconnected) { try await reply.next() }
    try await waitUntilConnected(client)
    #expect(try await allCommands(from: client) == [.sendPrompt(.init(sessionID: "s1", text: "hi"))])
  }

  @Test
  func promptCanTakeLongerThanTimeLimit() async throws {
    let client = try await makeConnectedClient()
    var reply = try await client.sendPrompt("hi", sessionID: "s1").makeAsyncIterator()
    try await daemon.waitForCommands(1)
    await clock.advance(by: .seconds(60))
    let id = daemon.commands[0].id
    try daemon.send(.update(.init(id: id, text: "one")))
    try daemon.send(.reply(.init(id: id, result: .turnCompleted)))
    #expect(try await reply.next() == "one")
    #expect(try await reply.next() == nil)
  }

  private let accept: @Sendable (ClientRequest.Command) -> ClientReply = {
    .reply(.init(id: $0.id, result: .commandAccepted(.init(result: "done", lastEvent: 7))))
  }

  /// Leaves the time limit as the only wait on the clock.
  private let connectForever: SyncClient.Connect = {
    try await Task.sleep(for: .seconds(3600))
    throw DaemonClientError.disconnected
  }

  private func makeClient(connect: SyncClient.Connect? = nil) throws -> SyncClient {
    try withDependencies {
      $0.continuousClock = clock
      $0.date.now = Date(timeIntervalSince1970: 0)
      $0.uuid = .incrementing
    } operation: {
      try SyncClient(file: folder.appending(path: "copy.sqlite"), connect: connect ?? { [daemon] in try await daemon.makeConnection() })
    }
  }

  private func makeConnectedClient() async throws -> SyncClient {
    let client = try makeClient()
    for await state in client.states where state.connection == .connected { break }
    return client
  }

  /// Advances the clock only as far as it takes.
  private func waitUntilConnected(_ client: SyncClient) async throws {
    while daemon.openConnections == 0 || client.state.connection != .connected {
      await clock.advance(by: .milliseconds(50))
      try await Task.sleep(for: .milliseconds(1))
    }
  }

  private func reconnect(_ client: SyncClient) async throws {
    daemon.dropConnections()
    try await waitUntilConnected(client)
  }

  /// Returns once something is waiting on the clock.
  private func waitForSleep() async throws {
    while (try? await clock.checkSuspension()) != nil { try await Task.sleep(for: .milliseconds(1)) }
  }

  /// Every command that the daemon has been sent. Sends one more first, which would arrive after any retry, and leaves it out.
  private func allCommands(from client: SyncClient) async throws -> [ClientCommand] {
    daemon.answerCommands(accept)
    _ = try await client.send(AddNote(text: "last"))
    return daemon.commands.dropLast().map(\.command)
  }
}

private struct AddNote: DaemonCommand {
  typealias Result = String
  static let name = "note.add"
  var text: String
}
