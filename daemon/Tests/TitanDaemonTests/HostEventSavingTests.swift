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
    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))))
    await session.receive(event(3, "c2", .textDelta(.init(text: "two"))))

    #expect(try await turn.next() == .text("one "))
    #expect(try await turn.next() == .text("two"))
    #expect(store.batches == [])

    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 3)
    #expect(store.batches == [[1, 2, 3]])

    await session.receive(event(4, "c2", .turnEnd(.init(reason: .completed))))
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
    await session.receive(event(2, "c2", .textDelta(.init(text: "hi"))))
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
    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))))
    await clock.advance(by: HostSession.saveInterval)
    #expect(await messages.nextAcknowledgement() == 2)

    await session.receive(event(2, "c2", .textDelta(.init(text: "one "))))
    await session.receive(event(1, "c2", .turnEnd(.init(reason: .completed))))
    await session.receive(event(3, "c2", .textDelta(.init(text: "two"))))
    await session.receive(event(3, "c2", .error(.init(code: .driverFailed, message: "No ink"))))
    await session.receive(event(4, "c2", .turnEnd(.init(reason: .completed))))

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
    await session.receive(event(3, "c1", .textDelta(.init(text: "late"))))
    await session.waitUntilEnded()
    await #expect(throws: AgentSessionError.ended(reason: "The host skipped an event.")) { try await session.send("hi") }
    #expect(store.batches == [[1]])
  }

  @Test
  func endedSessionSavesWhatArrivedWithoutWaiting() async throws {
    let store = TestHostEventStore()
    let (session, _) = try await startedSession(store)
    await session.end(reason: "Out of ink")
    await session.receive(event(2, "c1", .textDelta(.init(text: "late"))))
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

  /// A session that has received event 1, and the messages it sends after `startSession`.
  private func startedSession(_ store: TestHostEventStore) async throws -> (HostSession, AsyncStream<DaemonMessage>.Iterator) {
    let session = HostSession(id: "s1", events: store, clock: clock, logger: noOpLogger) {}
    let (messages, continuation) = AsyncStream<DaemonMessage>.makeStream()
    try await session.register(.init(protocolVersion: HostProtocolConstants.protocolVersion, sessionId: "s1"), messages: continuation)
    var iterator = messages.makeAsyncIterator()
    _ = await iterator.next()
    await session.receive(event(1, "c1", .sessionStarted))
    return (session, iterator)
  }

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
