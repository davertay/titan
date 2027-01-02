import ClientProtocol
import CustomDump
import DependenciesTestSupport
import Foundation
import SQLiteData
import Testing

@testable import DaemonStore

@Suite(.dependency(\.date.now, now), .timeLimit(.minutes(1)))
struct FollowTests {
  private let database: DaemonDatabase
  private let log: EventLog
  private let notesDatabase = NotesDatabase()

  init() throws {
    database = try notesDatabase.open()
    log = try EventLog(database: database, types: [NoteAdded.self, NoteRemoved.self])
  }

  @Test
  func passesOnEventsCommittedBeforeDuringAndAfterCatchUp() async throws {
    let count = EventLog.pageSize * 3
    try await addNotes(1...count)
    let follower = follow()
    let adding = Task {
      for id in (count + 1)...(count * 2) { try await addNotes(id...id) }
    }
    let received = try await follower.events(count * 2)
    expectNoDifference(received.map(\.sequence), Array(1...(count * 2)))
    try await adding.value

    try await addNotes((count * 2 + 1)...(count * 2 + 1))
    let last = try #require(try await follower.events(1).first)
    let saved = try #require(try Contents(database).events.last)
    expectNoDifference(last, LoggedEvent(sequence: count * 2 + 1, name: "note.added", payload: saved.payload))
  }

  @Test(arguments: [0, 2, 3])
  func startsAfterPositionWithinLog(sequence: Int) async throws {
    try await addNotes(1...3)
    let position = LogPosition(logID: try logID(), sequence: sequence)
    let follower = follow(from: position)
    #expect(try await follower.start() == position)
    try await addNotes(4...4)
    let received = try await follower.events(4 - sequence)
    expectNoDifference(received.map(\.sequence), Array((sequence + 1)...4))
  }

  @Test(arguments: [nil, ("another", 1), ("", 0), (nil, 4), (nil, -1), (nil, .max)] as [(String?, Int)?])
  func startsFromBeginningWithoutPositionInThisLog(position: (logID: String?, sequence: Int)?) async throws {
    try await addNotes(1...3)
    let logID = try logID()
    let follower = follow(from: position.map { LogPosition(logID: $0.logID ?? logID, sequence: $0.sequence) })
    #expect(try await follower.start() == LogPosition(logID: logID, sequence: 0))
    let received = try await follower.events(3)
    expectNoDifference(received.map(\.sequence), [1, 2, 3])
  }

  @Test
  func slowFollowerHoldsUpNoWritesAndReadsOnlyOnePageAhead() async throws {
    let count = EventLog.pageSize + 1
    try await addNotes(1...count)
    let (release, releasing) = AsyncStream<Void>.makeStream()
    let follower = follow { _ in
      for await _ in release {}
    }
    _ = try await follower.start()
    _ = try await follower.events(1)

    try await addNotes((count + 1)...(count + 1))
    try await database.writer.write { db in
      try EventRecord.find(count).update { $0.payload = "changed" }.execute(db)
    }
    releasing.finish()
    let rest = try await follower.events(count)
    expectNoDifference(rest.map(\.sequence), Array(2...(count + 1)))
    #expect(rest[count - 2].payload == "changed")
  }

  @Test
  func cancellingStopsListening() async throws {
    let follower = follow()
    _ = try await follower.start()
    #expect(database.logGrowth.listenerCount == 1)
    follower.task.cancel()
    await #expect(throws: CancellationError.self) { try await follower.task.value }
    #expect(database.logGrowth.listenerCount == 0)
  }

  @Test
  func unreadableLogEndsFollowing() async throws {
    try await database.writer.write { try $0.execute(sql: "DROP TABLE events") }
    let error = await #expect(throws: EventLogError.self) { try await log.follow(from: nil, onStart: { _ in }, onEvent: { _ in }) }
    guard case .unreadable(let reason) = error else {
      Issue.record("Unexpected error: \(String(describing: error))")
      return
    }
    #expect(reason.contains("events"))
  }

  private func addNotes(_ ids: ClosedRange<Int>) async throws {
    try await log.write { transaction in
      for id in ids { try transaction.append(NoteAdded(id: id, text: "note \(id)")) }
    }
  }

  private func logID() throws -> String {
    try #require(try database.writer.read { try LogIdentity.select(\.id).fetchOne($0) })
  }

  /// `onEvent` runs after the event is recorded.
  private func follow(from position: LogPosition? = nil, onEvent: @escaping @Sendable (LoggedEvent) async -> Void = { _ in }) -> Follower {
    let (starts, startContinuation) = AsyncStream<LogPosition>.makeStream()
    let (events, eventContinuation) = AsyncStream<LoggedEvent>.makeStream()
    let task = Task { [log] in
      defer {
        startContinuation.finish()
        eventContinuation.finish()
      }
      try await log.follow(from: position) {
        startContinuation.yield($0)
      } onEvent: {
        eventContinuation.yield($0)
        await onEvent($0)
      }
    }
    return Follower(task: task, starts: starts, received: events)
  }
}

private final class Follower: Sendable {
  let task: Task<Void, any Error>
  private let starts: AsyncStream<LogPosition>
  private let received: AsyncStream<LoggedEvent>

  init(task: Task<Void, any Error>, starts: AsyncStream<LogPosition>, received: AsyncStream<LoggedEvent>) {
    self.task = task
    self.starts = starts
    self.received = received
  }

  deinit {
    task.cancel()
  }

  func start() async throws -> LogPosition {
    for await start in starts { return start }
    throw CancellationError()
  }

  /// Waits for the next events.
  func events(_ count: Int) async throws -> [LoggedEvent] {
    var events: [LoggedEvent] = []
    for await event in received {
      events.append(event)
      if events.count == count { return events }
    }
    throw CancellationError()
  }
}
