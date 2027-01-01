import CustomDump
import DaemonEvents
import DependenciesTestSupport
import Foundation
import SQLiteData
import Synchronization
import Testing

@testable import DaemonStore

private let now = Date(timeIntervalSince1970: 1_234_567_890)

@Suite(.dependency(\.date.now, now))
final class CommandRunnerTests {
  private let folder = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
  private let handled = Counter()
  private let committed = Counter()

  deinit {
    try? FileManager.default.removeItem(at: folder)
  }

  @Test
  func savesEventsChangesAndResult() async throws {
    try await withRunner { database, runner in
      let result = try await runner.run(AddNote(text: "first"), id: "a")
      expectNoDifference(result, AddNote.Result(id: 1))
      let contents = try Contents(database)
      expectNoDifference(contents.events.map(\.name), ["note.added"])
      expectNoDifference(contents.notes, [Note(id: 1, text: "first")])
      expectNoDifference(
        contents.commands,
        [CommandRecord(commandID: "a", command: "note.add", outcome: #"{"result":{"id":1}}"#, createdAt: now)]
      )
    }
  }

  @Test
  func retryReturnsFirstResultEvenAfterReopening() async throws {
    let before = try await withRunner { database, runner in
      for _ in 1...2 {
        #expect(try await runner.run(AddNote(text: "first"), id: "a").id == 1)
      }
      return try Contents(database)
    }
    try await withRunner { database, runner in
      #expect(try await runner.run(AddNote(text: "first"), id: "a").id == 1)
      expectNoDifference(try Contents(database), before)
      #expect(handled.count == 1)
      #expect(committed.count == 1)
      #expect(try await runner.run(AddNote(text: "first"), id: "b").id == 2)
    }
  }

  @Test
  func copiesAtTheSameTimeRunOnce() async throws {
    try await withRunner { database, runner in
      let results = try await withThrowingTaskGroup(of: AddNote.Result.self) { group in
        for _ in 1...20 {
          group.addTask { try await runner.run(AddNote(text: "first"), id: "a") }
        }
        return try await group.reduce(into: []) { $0.append($1) }
      }
      expectNoDifference(results, Array(repeating: AddNote.Result(id: 1), count: 20))
      #expect(handled.count == 1)
      #expect(committed.count == 1)
      #expect(try Contents(database).events.count == 1)
    }
  }

  @Test
  func refusalIsSavedWithoutChangesAndReturnedAgain() async throws {
    let refusal = #"{"refusal":{"code":"emptyNote","message":"The note is empty."}}"#
    for _ in 1...2 {
      try await withRunner { database, runner in
        await #expect(throws: AddNoteHandler.refusal) { try await runner.run(AddNote(text: ""), id: "a") }
        let contents = try Contents(database)
        #expect(contents.events.isEmpty)
        #expect(contents.notes.isEmpty)
        let outcomes = try contents.commands.map { try sortedJSON($0.outcome) }
        expectNoDifference(outcomes, [refusal])
      }
    }
    #expect(handled.count == 1)
    #expect(committed.count == 0)
  }

  @Test(arguments: ["first", ""])
  func reusingIDForDifferentCommandThrowsAndKeepsSavedOutcome(text: String) async throws {
    let database = try openDatabase()
    let runner = try CommandRunner(
      eventLog: EventLog(database: database, types: [NoteAdded.self]),
      handlers: [AddNoteHandler(), CountNotesHandler(onHandle: { [handled] in handled.increment() })]
    )
    let first = await outcome { try await runner.run(AddNote(text: text), id: "a") }
    let before = try Contents(database)
    #expect(before.commands.count == 1)

    await #expect(throws: CommandRunnerError.reusedID("a", savedCommand: "note.add")) {
      try await runner.run(CountNotes(), id: "a")
    }
    #expect(handled.count == 0)
    expectNoDifference(try Contents(database), before)
    #expect(await outcome { try await runner.run(AddNote(text: text), id: "a") } == first)
    try database.close()
  }

  @Test
  func breakageSavesNothingAndRetryRuns() async throws {
    let handler = AddNoteHandler(onHandle: { [handled] _ in
      handled.increment()
      if handled.count == 1 { throw CancellationError() }
    })
    try await withRunner(handler) { database, runner in
      await #expect(throws: CancellationError.self) { try await runner.run(AddNote(text: "first"), id: "a") }
      try expectEmpty(database)
      #expect(committed.count == 0)
      #expect(try await runner.run(AddNote(text: "first"), id: "a").id == 1)
      #expect(committed.count == 1)
    }
  }

  @Test
  func refusalAfterCaughtAppendErrorIsBreakage() async throws {
    let handler = AddNoteHandler(onHandle: { transaction in
      try? transaction.append(NoteAdded(id: 1, text: "same ID"))
    })
    try await withRunner(handler) { database, runner in
      await #expect(throws: DatabaseError.self) { try await runner.run(AddNote(text: ""), id: "a") }
      try expectEmpty(database)
      #expect(committed.count == 0)
    }
  }

  @Test
  func failureToSaveResultRollsBack() async throws {
    try await withRunner { database, runner in
      try await database.writer.write {
        try $0.execute(sql: "CREATE TRIGGER broken BEFORE INSERT ON commandResults BEGIN SELECT RAISE(ABORT, 'broken'); END")
      }
      await #expect(throws: DatabaseError.self) { try await runner.run(AddNote(text: "first"), id: "a") }
      try expectEmpty(database)
      #expect(committed.count == 0)

      try await database.writer.write { try $0.execute(sql: "DROP TRIGGER broken") }
      #expect(try await runner.run(AddNote(text: "first"), id: "a").id == 1)
      #expect(committed.count == 1)
    }
  }

  @Test
  func workAfterCommitSeesCommittedChanges() async throws {
    let database = try openDatabase()
    let seen = Mutex<Contents?>(nil)
    let handler = AddNoteHandler(onCommit: { _ in
      let contents = try? Contents(database)
      seen.withLock { $0 = contents }
    })
    _ = try await makeRunner(database, handler).run(AddNote(text: "first"), id: "a")
    let contents = seen.withLock { $0 }
    #expect(contents?.notes.count == 1)
    #expect(contents?.commands.count == 1)
    try database.close()
  }

  @Test
  func cancellingCallerStopsNeitherCommandNorWorkAfterCommit() async throws {
    let (started, start) = AsyncStream<Void>.makeStream()
    let resume = DispatchSemaphore(value: 0)
    let database = try openDatabase()
    let workIsCancelled = Mutex<Bool?>(nil)
    let handler = AddNoteHandler(
      onHandle: { _ in
        start.finish()
        resume.wait()
      },
      onCommit: { _ in workIsCancelled.withLock { $0 = Task.isCancelled } }
    )
    let runner = try makeRunner(database, handler)
    let caller = Task { try await runner.run(AddNote(text: "first"), id: "a") }
    for await _ in started {}
    caller.cancel()
    resume.signal()
    #expect(try await caller.value.id == 1)
    #expect(workIsCancelled.withLock { $0 } == false)
    #expect(try Contents(database).commands.count == 1)
    try database.close()
  }

  @Test
  func reservedNamesAreRefused() throws {
    let database = try openDatabase()
    let eventLog = try EventLog(database: database, types: [])
    #expect(throws: CommandRunnerSetupError.reservedName("startSession")) {
      try CommandRunner(eventLog: eventLog, handlers: [ReservedNameHandler<StartSession>()])
    }
    #expect(throws: CommandRunnerSetupError.reservedName("sendPrompt")) {
      try CommandRunner(eventLog: eventLog, handlers: [ReservedNameHandler<SendPrompt>()])
    }
    try database.close()
  }

  @Test
  func unlistedCommandIsReportedAndSavesNothing() async throws {
    try await withRunner { database, runner in
      let error = CommandRunnerError.unlistedType("DaemonStoreTests.UnlistedAddNote")
      await withKnownIssue {
        await #expect(throws: error) { try await runner.run(UnlistedAddNote(), id: "a") }
      } matching: {
        $0.description.contains(error.localizedDescription)
      }
      try expectEmpty(database)
    }
  }

  /// Without a handler, uses one that counts how often it is called. Either way, work after a commit is counted.
  private func withRunner<Result>(
    _ handler: AddNoteHandler? = nil,
    _ body: (DaemonDatabase, CommandRunner) async throws -> Result
  ) async throws -> Result {
    var handler = handler ?? AddNoteHandler(onHandle: { [handled] _ in handled.increment() })
    handler.onCommit = { [committed] _ in committed.increment() }
    let database = try openDatabase()
    let result = try await body(database, makeRunner(database, handler))
    try database.close()
    return result
  }

  private func outcome(of run: () async throws -> AddNote.Result) async -> Result<AddNote.Result, CommandRefusal>? {
    do {
      return .success(try await run())
    } catch {
      return (error as? CommandRefusal).map { .failure($0) }
    }
  }

  private func openDatabase() throws -> DaemonDatabase {
    try DaemonDatabase(file: DatabaseFile(url: folder.appending(path: "daemon.sqlite")), migrator: .notes)
  }

  private func makeRunner(_ database: DaemonDatabase, _ handler: AddNoteHandler) throws -> CommandRunner {
    try CommandRunner(eventLog: EventLog(database: database, types: [NoteAdded.self]), handlers: [handler])
  }

  private func expectEmpty(_ database: DaemonDatabase) throws {
    expectNoDifference(try Contents(database), Contents())
  }

  private func sortedJSON(_ text: String) throws -> String {
    let object = try JSONSerialization.jsonObject(with: Data(text.utf8))
    return String(decoding: try JSONSerialization.data(withJSONObject: object, options: .sortedKeys), as: UTF8.self)
  }
}

private struct Contents: Equatable {
  var events: [EventRecord] = []
  var notes: [Note] = []
  var commands: [CommandRecord] = []
}

extension Contents {
  init(_ database: DaemonDatabase) throws {
    self = try database.writer.read { db in
      Contents(
        events: try EventRecord.order(by: \.sequence).fetchAll(db),
        notes: try Note.order(by: \.id).fetchAll(db),
        commands: try CommandRecord.order(by: \.commandID).fetchAll(db)
      )
    }
  }
}

private struct CountNotes: DaemonCommand {
  typealias Result = Int
  static let name = "note.count"
}

private struct CountNotesHandler: CommandHandler {
  var onHandle: @Sendable () -> Void

  func handle(_ command: CountNotes, in transaction: EventTransaction) throws -> Int {
    onHandle()
    return try Note.all.fetchCount(transaction.db)
  }
}

private struct StartSession: DaemonCommand {
  typealias Result = Bool
  static let name = "startSession"
}

private struct SendPrompt: DaemonCommand {
  typealias Result = Bool
  static let name = "sendPrompt"
}

private struct ReservedNameHandler<Command: DaemonCommand>: CommandHandler where Command.Result == Bool {
  func handle(_ command: Command, in transaction: EventTransaction) throws -> Bool { true }
}

private final class Counter: Sendable {
  private let value = Mutex(0)
  var count: Int { value.withLock { $0 } }
  func increment() { value.withLock { $0 += 1 } }
}
