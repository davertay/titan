import Dependencies
import DependenciesTestSupport
import HostProtocol
import Testing

@testable import TitanDaemon

@Suite(.timeLimit(.minutes(1)))
struct HostEventSavingTests {
  private let clock = TestClock()

  @Test
  func savesBatchesAndAcknowledgesLastEventOfEach() async throws {
    let store = TestHostEventStore()
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))), from: 1)
    await session.receive(event(3, "c2", .textDelta(.init(text: "two"))), from: 1)

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(store.batches == [])

    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 3)
    #expect(store.batches == [[1, 2, 3]])

    await session.receive(event(4, "c2", .turnEnd(.init(reason: .completed))), from: 1)
    #expect(try await turn.next() == nil)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 4)
    #expect(store.batches == [[1, 2, 3], [4]])
  }

  @Test
  func acknowledgesNothingBeforeCommit() async throws {
    let (commits, commit) = AsyncStream<Void>.makeStream()
    let (started, start) = AsyncStream<Void>.makeStream()
    let store = TestHostEventStore {
      start.yield()
      _ = await commits.first { _ in true }
    }
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    _ = await started.first { _ in true }

    // The command overtakes the acknowledgement, which is still waiting for the commit.
    _ = try await session.send("hi")
    await session.receive(event(2, "c2", .textDelta(.init(text: "hi"))), from: 1)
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
    let store = TestHostEventStore()
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))), from: 1)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 2)

    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))), from: 1)
    await session.receive(event(1, "c2", .turnEnd(.init(reason: .completed))), from: 1)
    await session.receive(event(3, "c2", .textDelta(.init(text: "two"))), from: 1)
    await session.receive(event(3, "c2", .error(.init(code: .driverFailed, message: "No ink"))), from: 1)
    await session.receive(event(4, "c2", .turnEnd(.init(reason: .completed))), from: 1)

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(try await turn.next() == nil)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 4)
    #expect(store.batches == [[1, 2], [3, 4]])
  }

  @Test
  func skippedEventEndsSession() async throws {
    let store = TestHostEventStore()
    let (session, _) = try await startedSession(store)
    await session.receive(event(3, "c1", .textDelta(.init(text: "late"))), from: 1)
    await session.waitUntilEnded()
    await #expect(throws: AgentSessionError.ended(reason: "The host skipped an event.")) { try await session.send("hi") }
    #expect(store.batches == [[1]])
  }

  @Test
  func endedSessionSavesWhatArrivedWithoutWaiting() async throws {
    let store = TestHostEventStore()
    let (session, _) = try await startedSession(store)
    await session.end(reason: "Out of ink")
    await session.receive(event(2, "c1", .textDelta(.init(text: "late"))), from: 1)
    await session.waitUntilEnded()
    #expect(store.batches == [[1]])
  }

  @Test
  func failedSaveEndsSessionWithoutAcknowledging() async throws {
    struct DiskFull: Error {}
    let store = TestHostEventStore { throw DiskFull() }
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.next() == nil)
    await session.waitUntilEnded()
    let ended = AgentSessionError.ended(reason: "The daemon couldn't save the host's events.")
    await #expect(throws: ended) { try await session.send("hi") }
  }

  @Test
  func reconnectedHostResumesAfterLastSavedEvent() async throws {
    let store = TestHostEventStore()
    var (session, messages) = try await startedSession(store)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 1)
    var turn = try await session.send("hi").makeAsyncIterator()
    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))), from: 1)
    await session.connectionLost(1, reason: "Dropped")
    await #expect(throws: AgentSessionError.busy) { try await session.send("again") }

    let (stream, continuation) = AsyncStream<DaemonMessage>.makeStream()
    #expect(try await session.register(registration, messages: continuation) == 2)
    var newMessages = stream.makeAsyncIterator()
    // Event 2 arrived, but isn't saved yet.
    #expect(await newMessages.next() == .resume(.init(seq: 1)))
    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))), from: 2)
    await session.receive(event(3, "c2", .textDelta(.init(text: "two"))), from: 2)
    await session.receive(event(4, "c2", .turnEnd(.init(reason: .completed))), from: 2)

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(try await turn.next() == nil)
    await clock.advance(by: HostSession.saveInterval)
    #expect(await newMessages.next() == .acknowledgement(.init(seq: 4)))
    #expect(store.batches == [[1], [2, 3, 4]])
  }

  @Test
  func ignoresEverythingFromReplacedConnection() async throws {
    let store = TestHostEventStore()
    var (session, messages) = try await startedSession(store)
    var turn = try await session.send("hi").makeAsyncIterator()
    _ = await messages.next()
    let (_, continuation) = AsyncStream<DaemonMessage>.makeStream()
    _ = try await session.register(registration, messages: continuation)
    #expect(await messages.next() == nil)

    #expect(await session.isCurrent(1) == false)
    await session.receive(event(2, "c2", .textDelta(.init(text: "old"))), from: 1)
    await session.end(reason: "Malformed", from: 1)
    await session.connectionLost(1, reason: "Dropped")
    await clock.advance(by: HostSession.reconnectLimit)
    await session.receive(event(2, "c2", .textDelta(.init(text: "new"))), from: 2)
    #expect(try await turn.next() == .text("new"))
  }

  /// A session that has received event 1, and the messages it sends after `startSession`.
  private func startedSession(_ store: TestHostEventStore) async throws -> (HostSession, AsyncStream<DaemonMessage>.Iterator) {
    let session = HostSession(id: "s1", events: store, clock: clock, logger: noOpLogger) {}
    let (messages, continuation) = AsyncStream<DaemonMessage>.makeStream()
    #expect(try await session.register(registration, messages: continuation) == 1)
    var iterator = messages.makeAsyncIterator()
    #expect(await iterator.next() == .resume(.init(seq: 0)))
    _ = await iterator.next()
    await session.receive(event(1, "c1", .sessionStarted), from: 1)
    return (session, iterator)
  }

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
