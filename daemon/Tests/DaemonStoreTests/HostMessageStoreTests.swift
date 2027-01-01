import CustomDump
import Foundation
import HostProtocol
import SQLiteData
import Testing

@testable import DaemonStore

struct HostMessageStoreTests {
  private let notesDatabase = NotesDatabase()

  @Test
  func savesEventsOfEachSession() async throws {
    let database = try notesDatabase.open()
    let store = HostMessageStore(database: database)
    try await store.save([started, delta(2, "one ")], sessionID: "s1")
    try await store.save([started], sessionID: "s2")
    try await store.save([delta(3, "two"), .init(seq: 4, commandId: "c2", event: .unknown(["type": "later"]))], sessionID: "s1")

    let records = try savedEvents(in: database)
    expectNoDifference(records.map(\.sessionID), ["s1", "s1", "s1", "s1", "s2"])
    expectNoDifference(records.map(\.seq), [1, 2, 3, 4, 1])
    expectNoDifference(records.map(\.commandID), ["c1", "c2", "c2", "c2", "c1"])
    let events = try records.map { try JSONDecoder().decode(HostEvent.self, from: Data($0.content.utf8)) }
    expectNoDifference(
      events,
      [.sessionStarted, .textDelta(.init(text: "one ")), .textDelta(.init(text: "two")), .unknown(["type": "later"]), .sessionStarted]
    )
    try expectEmpty(database)
  }

  @Test
  func savesNoneOfBatchThatRepeatsAnEvent() async throws {
    let database = try notesDatabase.open()
    let store = HostMessageStore(database: database)
    try await store.save([started], sessionID: "s1")
    await #expect(throws: DatabaseError.self) { try await store.save([delta(2, "lost"), started], sessionID: "s1") }
    expectNoDifference(try savedEvents(in: database).map(\.seq), [1])
  }

  @Test
  func finalEventRemovesItsCommand() async throws {
    let database = try notesDatabase.open()
    let store = HostMessageStore(database: database)
    for session in ["s1", "s2"] {
      try await store.save(.init(id: "c1", command: .startSession), sessionID: session)
      try await store.save(.init(id: "c2", command: .sendPrompt(.init(text: "hi"))), sessionID: session)
    }
    try await store.save([started, delta(2, "one")], sessionID: "s1")

    let records = try savedCommands(in: database)
    expectNoDifference(records.map(\.sessionID), ["s1", "s2", "s2"])
    expectNoDifference(records.map(\.commandID), ["c2", "c1", "c2"])
    let commands = try records.map { try JSONDecoder().decode(HostCommand.self, from: Data($0.content.utf8)) }
    expectNoDifference(commands, [.sendPrompt(.init(text: "hi")), .startSession, .sendPrompt(.init(text: "hi"))])
    try expectEmpty(database)

    try await store.save([.init(seq: 3, commandId: "c2", event: .turnEnd(.init(reason: .completed)))], sessionID: "s1")
    try await store.save([.init(seq: 1, commandId: "c1", event: .error(.init(code: .driverFailed, message: "No ink")))], sessionID: "s2")
    expectNoDifference(try savedCommands(in: database).map(\.sessionID), ["s2"])
    expectNoDifference(try savedCommands(in: database).map(\.commandID), ["c2"])
  }

  @Test
  func failedBatchKeepsItsCommand() async throws {
    let database = try notesDatabase.open()
    let store = HostMessageStore(database: database)
    try await store.save([delta(1, "one")], sessionID: "s1")
    try await store.save(.init(id: "c1", command: .startSession), sessionID: "s1")
    await #expect(throws: DatabaseError.self) { try await store.save([started], sessionID: "s1") }
    expectNoDifference(try savedCommands(in: database).map(\.commandID), ["c1"])
  }

  @Test
  func cancellingCallerDoesNotStopSave() async throws {
    let database = try notesDatabase.open()
    let store = HostMessageStore(database: database)
    let saving = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await store.save(.init(id: "c2", command: .startSession), sessionID: "s1")
      try await store.save([started], sessionID: "s1")
    }
    try await saving.value
    expectNoDifference(try savedCommands(in: database).map(\.commandID), ["c2"])
    expectNoDifference(try savedEvents(in: database).map(\.seq), [1])
  }

  private let started = HostMessage.Event(seq: 1, commandId: "c1", event: .sessionStarted)

  private func delta(_ seq: Int, _ text: String) -> HostMessage.Event {
    .init(seq: seq, commandId: "c2", event: .textDelta(.init(text: text)))
  }

  private func savedCommands(in database: DaemonDatabase) throws -> [HostCommandRecord] {
    try database.writer.read { try HostCommandRecord.order(by: \.position).fetchAll($0) }
  }

  private func savedEvents(in database: DaemonDatabase) throws -> [HostEventRecord] {
    try database.writer.read { try HostEventRecord.order { ($0.sessionID, $0.seq) }.fetchAll($0) }
  }
}
