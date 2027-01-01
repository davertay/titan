import CustomDump
import Foundation
import HostProtocol
import SQLiteData
import Testing

@testable import DaemonStore

struct HostEventStoreTests {
  private let notesDatabase = NotesDatabase()

  @Test
  func savesEventsOfEachSession() async throws {
    let database = try notesDatabase.open()
    let store = HostEventStore(database: database)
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
    let store = HostEventStore(database: database)
    try await store.save([started], sessionID: "s1")
    await #expect(throws: DatabaseError.self) { try await store.save([delta(2, "lost"), started], sessionID: "s1") }
    expectNoDifference(try savedEvents(in: database).map(\.seq), [1])
  }

  @Test
  func cancellingCallerDoesNotStopSave() async throws {
    let database = try notesDatabase.open()
    let store = HostEventStore(database: database)
    let saving = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      try await store.save([started], sessionID: "s1")
    }
    try await saving.value
    expectNoDifference(try savedEvents(in: database).map(\.seq), [1])
  }

  private let started = HostMessage.Event(seq: 1, commandId: "c1", event: .sessionStarted)

  private func delta(_ seq: Int, _ text: String) -> HostMessage.Event {
    .init(seq: seq, commandId: "c2", event: .textDelta(.init(text: text)))
  }

  private func savedEvents(in database: DaemonDatabase) throws -> [HostEventRecord] {
    try database.writer.read { try HostEventRecord.order { ($0.sessionID, $0.seq) }.fetchAll($0) }
  }
}
