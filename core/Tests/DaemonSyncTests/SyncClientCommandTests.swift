import ClientProtocol
import DaemonClient
import DaemonEvents
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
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
    daemon.answerCommands(accept())
    daemon.dropConnections()
    try await waitUntilConnected(client)
    #expect(try await sending.value == CommandAccepted(result: "done", lastEvent: nil))
    #expect(daemon.commands.count == 2)
    #expect(daemon.commands[0] == daemon.commands[1])
    #expect(try await client.send(AddNote(text: "hi")).result == "done")
    #expect(daemon.commands[2].id != daemon.commands[0].id)
  }

  @Test
  func commandSentWhileDisconnectedRunsOnceConnected() async throws {
    daemon.setFailure(.unreachable(port: 1))
    daemon.answerCommands(accept())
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
    daemon.setLog([unknownEvent])
    daemon.answerCommands(accept(lastEvent: 1))
    let client = try await makeConnectedClient()
    for await state in client.states where state.unappliedEvent != nil { break }
    #expect(try await client.send(AddNote(text: "hi")).result == "done")
    try await reconnect(client)
    #expect(try await client.send(AddNote(text: "hi")).result == "done")
  }

  @Test
  func commandReturnsOnceCopyHasAllItsEvents() async throws {
    daemon.answerCommands(accept(lastEvent: 2))
    let client = try await makeConnectedClient()
    let isFinished = LockIsolated(false)
    let sending = Task {
      let accepted = try await client.send(AddNote(text: "hi"))
      isFinished.setValue(true)
      return (accepted, try await notes(in: client))
    }
    try await daemon.waitForCommands(1)
    try await waitUntilEarlierAnswersArrive(at: client)
    try daemon.append(added(1))
    while try await notes(in: client) != [1] { try await Task.sleep(for: .milliseconds(1)) }
    #expect(!isFinished.value)
    try daemon.append(added(2))
    let (accepted, notes) = try await sending.value
    #expect(accepted == CommandAccepted(result: "done", lastEvent: 2))
    #expect(notes == [1, 2])
  }

  @Test
  func commandWhoseEventsAreAlreadyCopiedReturnsWithoutWaiting() async throws {
    daemon.setLog([added(1), added(2)])
    daemon.answerCommands(accept(lastEvent: 2))
    let client = try await makeConnectedClient()
    while try await notes(in: client) != [1, 2] { try await Task.sleep(for: .milliseconds(1)) }
    #expect(try await client.send(AddNote(text: "hi")).lastEvent == 2)
    await client.stop()

    let reopened = try await makeConnectedClient()
    #expect(try await reopened.send(AddNote(text: "hi")).lastEvent == 2)
    #expect(daemon.subscriptions.last == LogPosition(logID: "log", sequence: 2))
  }

  @Test
  func retriedCommandWaitsForItsEventsAcrossDroppedConnection() async throws {
    let client = try await makeConnectedClient()
    let sending = Task {
      _ = try await client.send(AddNote(text: "hi"))
      return try await notes(in: client)
    }
    try await daemon.waitForCommands(1)
    try await reconnect(client)
    try await daemon.waitForCommands(2)
    try daemon.send(accept(lastEvent: 2)(daemon.commands[1]))
    try await waitUntilEarlierAnswersArrive(at: client)
    daemon.setLog([added(1), added(2)])
    try await reconnect(client)
    #expect(try await sending.value == [1, 2])
    #expect(daemon.commands.count == 3)
  }

  @Test
  func commandReturnsWhenSyncingStopsDuringWait() async throws {
    let client = try await makeConnectedClient()
    let sending = try await sendAndStartWaiting(client)
    try daemon.append(unknownEvent)
    #expect(try await sending.value.result == "done")
    #expect(client.state.unappliedEvent != nil)
  }

  @Test
  func commandReturnsWhenClientStopsDuringWait() async throws {
    let client = try await makeConnectedClient()
    let sending = try await sendAndStartWaiting(client)
    await client.stop()
    #expect(try await sending.value.result == "done")
  }

  @Test
  func waitForEventsCountsTowardsTimeLimit() async throws {
    let client = try await makeConnectedClient()
    let isFinished = LockIsolated(false)
    let sending = Task {
      defer { isFinished.setValue(true) }
      return try await client.send(AddNote(text: "hi"))
    }
    try await waitForSleep()
    try await daemon.waitForCommands(1)
    await clock.advance(by: .seconds(10))
    try daemon.send(accept(lastEvent: 1)(daemon.commands[0]))
    try await waitUntilEarlierAnswersArrive(at: client)
    await clock.advance(by: .milliseconds(9_999))
    #expect(!isFinished.value)
    await clock.advance(by: .milliseconds(1))
    #expect(try await sending.value == CommandAccepted(result: "done", lastEvent: 1))
  }

  @Test
  func cancellingEndsWaitForEvents() async throws {
    let client = try await makeConnectedClient()
    let sending = try await sendAndStartWaiting(client)
    sending.cancel()
    #expect(try await sending.value.result == "done")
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

  private let unknownEvent = LoggedEvent(sequence: 1, name: "note.later", payload: "{}")

  private func accept(lastEvent: Int? = nil) -> @Sendable (ClientRequest.Command) -> ClientReply {
    { .reply(.init(id: $0.id, result: .commandAccepted(.init(result: "done", lastEvent: lastEvent)))) }
  }

  /// Sends a command whose event the copy doesn't have, and returns once its answer has arrived.
  private func sendAndStartWaiting(_ client: SyncClient) async throws -> Task<CommandAccepted<String>, any Error> {
    let sending = Task { try await client.send(AddNote(text: "hi")) }
    try await daemon.waitForCommands(1)
    try daemon.send(accept(lastEvent: 1)(daemon.commands[0]))
    try await waitUntilEarlierAnswersArrive(at: client)
    return sending
  }

  /// Sends one more command, because answers arrive in order.
  private func waitUntilEarlierAnswersArrive(at client: SyncClient) async throws {
    daemon.answerCommands(accept())
    _ = try await client.send(AddNote(text: "last"))
  }

  /// Leaves the time limit as the only wait on the clock.
  private let connectForever: SyncClient.Connect = {
    try await Task.sleep(for: .seconds(3600))
    throw DaemonClientError.disconnected
  }

  private func makeClient(connect: SyncClient.Connect? = nil) throws -> SyncClient {
    let copy = try SyncedCopy(file: folder.appending(path: "copy.sqlite"), eventTypes: [NoteAdded.self]) { $0.registerNotes() }
    return withDependencies {
      $0.continuousClock = clock
      $0.date.now = Date(timeIntervalSince1970: 0)
      $0.uuid = .incrementing
    } operation: {
      SyncClient(copy: copy, connect: connect ?? { [daemon] in try await daemon.makeConnection() })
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
    try await waitUntilEarlierAnswersArrive(at: client)
    return daemon.commands.dropLast().map(\.command)
  }
}

private struct AddNote: DaemonCommand {
  typealias Result = String
  static let name = "note.add"
  var text: String
}
