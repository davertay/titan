import DaemonStore
import Dependencies
import DependenciesTestSupport
import Foundation
import HostProtocol
import Testing

@testable import TitanDaemon

@Suite(.timeLimit(.minutes(1)))
struct HostMessageSavingTests {
  private let clock = TestClock()

  @Test
  func savesBatchesAndAcknowledgesLastEventOfEach() async throws {
    let store = TestHostMessageStore()
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    await session.receive(event(2, promptID, .textDelta(.init(text: "one "))), from: 1)
    await session.receive(event(3, promptID, .textDelta(.init(text: "two"))), from: 1)

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(store.batches == [])

    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 3)
    #expect(store.batches == [[1, 2, 3]])

    await session.receive(event(4, promptID, .turnEnd(.init(reason: .completed))), from: 1)
    #expect(try await turn.next() == nil)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 4)
    #expect(store.batches == [[1, 2, 3], [4]])
  }

  @Test
  func acknowledgesNothingBeforeCommit() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore {
      start.yield()
      _ = await commits.first { _ in true }
    }
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    _ = await started.first { _ in true }

    // The command overtakes the acknowledgement, which is still waiting for the commit.
    _ = try await session.send("hi")
    await session.receive(event(2, promptID, .textDelta(.init(text: "hi"))), from: 1)
    guard case .command = await messages.next() else {
      Issue.record("Acknowledged before the commit")
      return
    }
    commit.yield()
    #expect(await messages.nextAcknowledgement() == 1)
    #expect(store.batches == [[1]])

    await clock.advance(by: HostSession.saveInterval)
    _ = await started.first { _ in true }
    commit.yield()
    #expect(await messages.nextAcknowledgement() == 2)
    #expect(store.batches == [[1], [2]])
  }

  @Test
  func ignoresRepeatedEvents() async throws {
    let store = TestHostMessageStore()
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    await session.receive(event(2, promptID, .textDelta(.init(text: "one "))), from: 1)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 2)

    await session.receive(event(2, promptID, .textDelta(.init(text: "one "))), from: 1)
    await session.receive(event(1, promptID, .turnEnd(.init(reason: .completed))), from: 1)
    await session.receive(event(3, promptID, .textDelta(.init(text: "two"))), from: 1)
    await session.receive(event(3, promptID, .error(.init(code: .driverFailed, message: "No ink"))), from: 1)
    await session.receive(event(4, promptID, .turnEnd(.init(reason: .completed))), from: 1)

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(try await turn.next() == nil)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 4)
    #expect(store.batches == [[1, 2], [3, 4]])
  }

  @Test
  func skippedEventEndsSession() async throws {
    let store = TestHostMessageStore()
    let (session, _) = try await startedSession(store)
    await session.receive(event(3, startID, .textDelta(.init(text: "late"))), from: 1)
    await session.waitUntilEnded()
    await #expect(throws: AgentSessionError.ended(reason: "The host skipped an event.")) { try await session.send("hi") }
    #expect(store.batches == [[1]])
  }

  @Test
  func endedSessionSavesWhatArrivedWithoutWaiting() async throws {
    let store = TestHostMessageStore()
    let (session, _) = try await startedSession(store)
    await session.end(reason: "Out of ink")
    await session.receive(event(2, startID, .textDelta(.init(text: "late"))), from: 1)
    await session.waitUntilEnded()
    #expect(store.batches == [[1]])
  }

  @Test
  func failedSaveEndsSessionWithoutAcknowledging() async throws {
    struct DiskFull: Error {}
    let store = TestHostMessageStore { throw DiskFull() }
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.next() == nil)
    await session.waitUntilEnded()
    let ended = AgentSessionError.ended(reason: "The daemon couldn't save the host's events.")
    await #expect(throws: ended) { try await session.send("hi") }
  }

  @Test
  func reconnectedHostResumesAfterLastSavedEvent() async throws {
    let store = TestHostMessageStore()
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 1)
    var turn = try await session.send("hi").makeAsyncIterator()
    await session.receive(event(2, promptID, .textDelta(.init(text: "one "))), from: 1)
    await session.connectionLost(1, reason: "Dropped")
    await #expect(throws: AgentSessionError.busy) { try await session.send("again") }

    let (stream, continuation) = AsyncStream<DaemonMessage>.makeStream()
    #expect(try await session.register(registration, messages: continuation) == 2)
    var newMessages = stream.makeAsyncIterator()
    // Event 2 arrived, but isn't saved yet.
    #expect(await newMessages.next() == .resume(.init(seq: 1)))
    #expect(await newMessages.next() == .command(promptCommand))
    await session.receive(event(2, promptID, .textDelta(.init(text: "one "))), from: 2)
    await session.receive(event(3, promptID, .textDelta(.init(text: "two"))), from: 2)
    await session.receive(event(4, promptID, .turnEnd(.init(reason: .completed))), from: 2)

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(try await turn.next() == nil)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await newMessages.next() == .acknowledgement(.init(seq: 4)))
    #expect(store.batches == [[1], [2, 3, 4]])
  }

  @Test
  func savesCommandBeforeSendingIt() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore(commitCommand: { command in
      guard case .sendPrompt = command else { return }
      start.yield()
      _ = await commits.first { _ in true }
    })
    var (session, messages) = try await startedSession(store)
    let sending = Task { [session] in try await session.send("hi") }
    _ = await started.first { _ in true }

    await #expect(throws: AgentSessionError.busy) { try await session.send("again") }
    // The acknowledgement overtakes the command, which is still waiting for the commit.
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.next() == .acknowledgement(.init(seq: 1)))
    commit.yield()
    _ = try await sending.value
    #expect(await messages.next() == .command(promptCommand))
    #expect(store.commands.map(\.id) == [startID, promptID])
  }

  @Test
  func commandSavedDuringReconnectIsSentOnce() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore(commitCommand: { command in
      guard case .sendPrompt = command else { return }
      start.yield()
      _ = await commits.first { _ in true }
    })
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 1)
    let sending = Task { [session] in try await session.send("hi") }
    _ = await started.first { _ in true }

    var newMessages = try await reconnect(session)
    commit.yield()
    _ = try await sending.value
    await session.end(reason: "Out of ink")
    #expect(await newMessages.next() == .resume(.init(seq: 1)))
    #expect(await newMessages.next() == .command(promptCommand))
    #expect(await newMessages.next() == nil)
  }

  @Test
  func commandIsResentUntilItsFinalEventIsSaved() async throws {
    var (session, messages) = try await startedSession(TestHostMessageStore())
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 1)
    _ = try await session.send("hi")

    var second = try await reconnect(session)
    #expect(await second.next() == .resume(.init(seq: 1)))
    #expect(await second.next() == .command(promptCommand))
    await session.receive(event(2, promptID, .textDelta(.init(text: "hi"))), from: 2)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await second.next() == .acknowledgement(.init(seq: 2)))

    // The turn ends, but that isn't saved yet.
    await session.receive(event(3, promptID, .turnEnd(.init(reason: .completed))), from: 2)
    var third = try await reconnect(session)
    #expect(await third.next() == .resume(.init(seq: 2)))
    #expect(await third.next() == .command(promptCommand))
    await clock.advance(by: HostSession.saveInterval)
    #expect(await third.next() == .acknowledgement(.init(seq: 3)))

    var fourth = try await reconnect(session)
    await session.end(reason: "Out of ink")
    #expect(await fourth.next() == .resume(.init(seq: 3)))
    #expect(await fourth.next() == nil)
  }

  @Test
  func restartedSessionDoesNotReuseCommandIDs() async throws {
    let store = TestHostMessageStore()
    for _ in 1...2 {
      let session = HostSession(id: "s1", tokenHash: testHostToken.hash, store: store, clock: clock, uuid: .init { UUID() }, logger: noOpLogger) {}
      _ = try await reconnect(session)
      await session.end(reason: "Out of ink")
    }
    #expect(Set(store.commands.map(\.id)).count == 2)
  }

  @Test
  func failedCommandSaveEndsSessionWithoutSending() async throws {
    struct DiskFull: Error {}
    let store = TestHostMessageStore(commitCommand: { command in
      if case .sendPrompt = command { throw DiskFull() }
    })
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    let ended = AgentSessionError.ended(reason: "The daemon couldn't save a command for the host.")
    await #expect(throws: ended) { try await turn.next() }
    #expect(await messages.next() == nil)
    await session.waitUntilEnded()
  }

  @Test
  func startWaitsUntilSessionIsSaved() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore(commitSession: {
      start.yield()
      _ = await commits.first { _ in true }
    })
    let (session, starting) = try await startingSession(store)
    _ = await started.first { _ in true }
    #expect(store.sessions == [:])
    commit.yield()
    try await starting.value
    #expect(store.sessions == ["s1": testHostToken.hash])

    await session.end(reason: "Out of ink")
    await session.waitUntilEnded()
    #expect(store.sessions == [:])
  }

  @Test
  func sessionThatEndsWhileBeingSavedIsRemoved() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore(commitSession: {
      start.yield()
      _ = await commits.first { _ in true }
    })
    let (session, starting) = try await startingSession(store)
    _ = await started.first { _ in true }
    await session.end(reason: "Out of ink")
    commit.yield()
    await #expect(throws: AgentSessionError.startFailed(reason: "Out of ink")) { try await starting.value }
    await session.waitUntilEnded()
    #expect(store.sessions == [:])
  }

  @Test
  func failedSessionSaveFailsStart() async throws {
    struct DiskFull: Error {}
    let (session, starting) = try await startingSession(TestHostMessageStore(commitSession: { throw DiskFull() }))
    let reason = "The daemon couldn't save the session."
    await #expect(throws: AgentSessionError.startFailed(reason: reason)) { try await starting.value }
    await session.waitUntilEnded()
  }

  @Test
  func leavingSavesWhatArrivedAndTellsClientThatTurnCarriesOn() async throws {
    let store = TestHostMessageStore()
    var (session, messages) = try await runningSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    #expect(await messages.next() == .command(promptCommand))
    await session.receive(event(2, promptID, .textDelta(.init(text: "one"))), from: 1)

    // The clock never moves, so nothing waits for the next batch.
    await session.leave(reason: "Stopping")
    #expect(store.batches == [[1, 2]])
    #expect(try await turn.next() == .text("one"))
    await #expect(throws: AgentSessionError.daemonRestarting) { try await turn.next() }
    #expect(store.sessions == ["s1": testHostToken.hash])
    #expect(await session.hasEnded == false)

    while let message = await messages.next() { #expect(message == .acknowledgement(.init(seq: 2))) }
    await session.receive(event(3, promptID, .textDelta(.init(text: "two"))), from: 1)
    #expect(store.batches == [[1, 2]])
    await #expect(throws: HostRefusal.daemonRestarting) { try await reconnect(session) }
  }

  @Test
  func promptStillBeingSavedWhenSessionIsLeftCarriesOn() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore(commitCommand: { command in
      guard case .sendPrompt = command else { return }
      start.yield()
      _ = await commits.first { _ in true }
    })
    let (session, _) = try await runningSession(store)
    let sending = Task { try await session.send("hi") }
    _ = await started.first { _ in true }
    await session.leave(reason: "Stopping")
    commit.yield()
    let turn = try await sending.value
    await #expect(throws: AgentSessionError.daemonRestarting) { for try await _ in turn {} }
    #expect(store.commands.last == promptCommand)
  }

  @Test
  func leavingEndsSessionIfItsEventsCannotBeSaved() async throws {
    struct DiskFull: Error {}
    let (session, _) = try await runningSession(TestHostMessageStore(commit: { throw DiskFull() }))
    let turn = try await session.send("hi")
    await session.leave(reason: "Stopping")
    let ended = AgentSessionError.ended(reason: "The daemon couldn't save the host's events.")
    await #expect(throws: ended) { for try await _ in turn {} }
  }

  @Test
  func leavingEndsSessionThatIsStillBeingSaved() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostMessageStore(commitSession: {
      start.yield()
      _ = await commits.first { _ in true }
    })
    let (session, starting) = try await startingSession(store)
    _ = await started.first { _ in true }
    async let left: Void = session.leave(reason: "Stopping")
    while await !session.hasEnded { await Task.yield() }
    commit.yield()
    await #expect(throws: AgentSessionError.startFailed(reason: "Stopping")) { try await starting.value }
    await left
    #expect(store.sessions == [:])
  }

  /// The first turn ended just before the daemon crashed, so its end wasn't saved.
  @Test
  func restoredSessionIsBusyWithItsNewestPrompt() async throws {
    let store = TestHostMessageStore()
    let first = DaemonMessage.Command(id: "c1", command: .sendPrompt(.init(text: "first")))
    let second = DaemonMessage.Command(id: "c2", command: .sendPrompt(.init(text: "second")))
    let saved = SavedHostSession(id: "s1", tokenHash: testHostToken.hash, unfinishedCommands: [first, second], lastSeq: 4)
    let session = HostSession(
      id: saved.id,
      tokenHash: saved.tokenHash,
      restoring: saved,
      store: store,
      clock: clock,
      uuid: .incrementing,
      logger: noOpLogger,
      onEnd: {}
    )
    await session.waitForReturn()
    var messages = try await reconnect(session)
    #expect(await messages.next() == .resume(.init(seq: 4)))
    #expect(await messages.next() == .command(first))
    #expect(await messages.next() == .command(second))

    await session.receive(event(5, "c1", .turnEnd(.init(reason: .completed))), from: 1)
    await #expect(throws: AgentSessionError.busy) { try await session.send("third") }
    await session.receive(event(6, "c2", .textDelta(.init(text: "second"))), from: 1)
    await session.receive(event(7, "c2", .turnEnd(.init(reason: .completed))), from: 1)
    _ = try await session.send("third")
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 7)
    #expect(store.batches == [[5, 6, 7]])
  }

  @Test
  func ignoresEverythingFromReplacedConnection() async throws {
    let store = TestHostMessageStore()
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    _ = await messages.next()
    let (_, continuation) = AsyncStream<DaemonMessage>.makeStream()
    _ = try await session.register(registration, messages: continuation)
    #expect(await messages.next() == nil)

    #expect(await session.isCurrent(1) == false)
    await session.receive(event(2, promptID, .textDelta(.init(text: "old"))), from: 1)
    await session.end(reason: "Malformed", from: 1)
    await session.connectionLost(1, reason: "Dropped")
    await clock.advance(by: HostSession.reconnectLimit)
    await session.receive(event(2, promptID, .textDelta(.init(text: "new"))), from: 2)
    #expect(try await turn.next() == .text("new"))
  }

  /// A session that has received event 1, and the messages it sends after `startSession`.
  private func startedSession(_ store: TestHostMessageStore) async throws -> (HostSession, AsyncStream<DaemonMessage>.Iterator) {
    let session = HostSession(id: "s1", tokenHash: testHostToken.hash, store: store, clock: clock, uuid: .incrementing, logger: noOpLogger) {}
    let (messages, continuation) = AsyncStream<DaemonMessage>.makeStream()
    #expect(try await session.register(registration, messages: continuation) == 1)
    var iterator = messages.makeAsyncIterator()
    #expect(await iterator.next() == .resume(.init(seq: 0)))
    _ = await iterator.next()
    await session.receive(event(1, startID, .sessionStarted), from: 1)
    return (session, iterator)
  }

  /// Like `startedSession`, but clients can have the session's ID.
  private func runningSession(_ store: TestHostMessageStore) async throws -> (HostSession, AsyncStream<DaemonMessage>.Iterator) {
    let (session, messages) = try await startedSession(store)
    try await session.start { TestHostProcess() }
    return (session, messages)
  }

  /// A session whose host has just started it, and the task that waits for the start to finish.
  private func startingSession(_ store: TestHostMessageStore) async throws -> (HostSession, Task<Void, any Error>) {
    let (session, _) = try await startedSession(store)
    return (session, Task { try await session.start { TestHostProcess() } })
  }

  /// Registers a new connection and returns the messages it gets.
  private func reconnect(_ session: HostSession) async throws -> AsyncStream<DaemonMessage>.Iterator {
    let (messages, continuation) = AsyncStream<DaemonMessage>.makeStream()
    _ = try await session.register(registration, messages: continuation)
    return messages.makeAsyncIterator()
  }

  private let startID = UUID(0).uuidString
  private let promptID = UUID(1).uuidString
  private var promptCommand: DaemonMessage.Command { .init(id: promptID, command: .sendPrompt(.init(text: "hi"))) }
  private let registration = HostMessage.Register(protocolVersion: HostProtocolConstants.protocolVersion, sessionId: "s1")

  private func event(_ seq: Int, _ commandID: String, _ event: HostEvent) -> HostMessage {
    .event(.init(seq: seq, commandId: commandID, event: event))
  }
}

extension AsyncStream<DaemonMessage>.Iterator {
  /// Skips commands.
  fileprivate mutating func nextAcknowledgement() async -> Int? {
    while let message = await next() {
      if case .acknowledgement(let acknowledgement) = message { return acknowledgement.seq }
    }
    return nil
  }
}
