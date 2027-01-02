import ClientProtocol
import CustomDump
import DaemonClient
import DaemonEvents
import DependenciesTestSupport
import Foundation
import JSONCoding
import Logging
import SQLiteData
import Testing

@testable import DaemonStore
@testable import TitanDaemon

@Suite(
  .dependencies {
    $0.continuousClock = ContinuousClock()
    $0.date.now = Date(timeIntervalSince1970: 1_234_567_890)
    $0.uuid = .init { UUID() }
  },
  .timeLimit(.minutes(1))
)
final class ClientCommandTests {
  private let file = DatabaseFile(url: FileManager.default.temporaryDirectory.appending(path: "\(UUID().uuidString)/daemon.sqlite"))

  deinit {
    try? FileManager.default.removeItem(at: file.url.deletingLastPathComponent())
  }

  @Test
  func returnsResultAndLogsEvent() async throws {
    let reply = try await withSayingDaemon { port in
      try await withClient(port) {
        try await $0.exchange(#"{"type":"command","id":"c1","command":{"type":"test.say","content":{"text":"hi"}}}"#)
      }
    }
    #expect(reply == #"{"id":"c1","result":{"content":{"runs":1},"lastEvent":1,"type":"commandAccepted"},"type":"reply"}"#)
    let saved = try savedRecords()
    expectNoDifference(saved.events.map(\.name), ["test.said"])
    expectNoDifference(saved.events.map(\.payload), [#"{"text":"hi"}"#])
    expectNoDifference(saved.commands.map(\.commandID), ["c1"])
  }

  @Test(arguments: [Say(text: "hi"), Say(text: "", refuses: true)])
  func sameIDGetsSameReply(command: Say) async throws {
    let handler = SayHandler()
    var replies: [String] = []
    for _ in 1...2 {
      replies += try await withSayingDaemon(handler) { port in
        var replies: [String] = []
        for _ in 1...2 {
          replies.append(try await withClient(port) { try await $0.send(command, id: "c1") })
        }
        return replies
      }
    }
    #expect(replies.count == 4)
    #expect(Set(replies).count == 1)
    #expect(handler.runs.count == 1)
    #expect(try savedRecords().commands.count == 1)
  }

  @Test(arguments: [#"{"type":"test.listen","content":{}}"#, #"{"type":"test.say","content":{"text":"bye"}}"#])
  func reusingIDForDifferentCommandIsRefused(command: String) async throws {
    let (first, reused, retried) = try await withSayingDaemon { port in
      try await withClient(port) { client in
        (
          try await client.send(Say(text: "hi"), id: "c1"),
          try await client.exchange(#"{"type":"command","id":"c1","command":\#(command)}"#),
          try await client.send(Say(text: "hi"), id: "c1")
        )
      }
    }
    #expect(
      reused
        == #"{"code":"reusedId","id":"c1","message":"The command ID \"c1\" was already used for another command, \"test.say\". Send this command with a new ID.","type":"error"}"#
    )
    #expect(retried == first)
    expectNoDifference(try savedRecords().commands.map(\.command), ["test.say"])
  }

  @Test
  func unreadableSavedResultIsNotReportedAsUnchanged() async throws {
    let handler = SayHandler()
    let log = LogRecorder()
    func say() async throws -> String {
      try await withSayingDaemon(handler, logger: log.logger) { port in
        try await withClient(port) { try await $0.send(Say(text: "hi"), id: "c1") }
      }
    }
    _ = try await say()
    let database = try DaemonDatabase(file: file)
    try await database.writer.write { try $0.execute(sql: #"UPDATE commandResults SET outcome = '{"result":{"old":1}}'"#) }
    try database.close()

    #expect(
      try await say()
        == #"{"code":"unreadableResult","id":"c1","message":"The command \"test.say\" with the ID \"c1\" already ran, but this daemon can't read its saved result.","type":"error"}"#
    )
    #expect(handler.runs.count == 1)
    #expect(log.warnings.contains { $0.contains("saved result") && $0.contains("c1") })
  }

  @Test
  func refusalReachesClient() async throws {
    let reply = try await withSayingDaemon { port in
      try await withClient(port) { try await $0.send(Say(text: "", refuses: true), id: "c1") }
    }
    #expect(reply == #"{"code":"tooLoud","id":"c1","message":"Not so loud.","type":"error"}"#)
    #expect(try savedRecords().events.isEmpty)
  }

  @Test
  func breakageIsLoggedButNotRevealed() async throws {
    let log = LogRecorder()
    let handler = SayHandler(onHandle: { runs in
      if runs == 1 { throw Breakage(detail: "out of ink") }
    })
    let (broken, retried) = try await withSayingDaemon(handler, logger: log.logger) { port in
      try await withClient(port) { client in
        (try await client.send(Say(text: "private-content"), id: "c1"), try await client.send(Say(text: "hi"), id: "c1"))
      }
    }
    #expect(
      broken
        == #"{"code":"commandFailed","id":"c1","message":"The command failed and changed nothing. The daemon's log has the reason.","type":"error"}"#
    )
    let entry = try #require(log.warnings.first { $0.contains("out of ink") })
    #expect(entry.hasPrefix("error "))
    #expect(entry.contains("test.say"))
    #expect(entry.contains("c1"))
    #expect(!log.text.contains("private-content"))
    #expect(retried.contains(#""runs":2"#))
    #expect(try savedRecords().events.count == 1)
  }

  @Test
  func unknownAndUnreadableCommandsAreNotSaved() async throws {
    let handler = SayHandler()
    let replies = try await withSayingDaemon(handler) { port in
      try await withClient(port) { client in
        var replies: [String] = []
        for command in [
          #"{"type":"later","content":{"text":"hi"}}"#,
          #"{"type":"test.say","content":{"text":1}}"#,
          #"{"type":"test.say"}"#,
        ] {
          replies.append(try await client.exchange(#"{"type":"command","id":"c1","command":\#(command)}"#))
        }
        return replies
      }
    }
    let unreadable = #"{"code":"invalid","id":"c1","message":"The content of the command \"test.say\" isn't valid.","type":"error"}"#
    expectNoDifference(
      replies,
      [
        #"{"code":"unsupported","id":"c1","message":"This daemon doesn't know the command \"later\".","type":"error"}"#,
        unreadable,
        unreadable,
      ]
    )
    #expect(handler.runs.count == 0)
    let saved = try savedRecords()
    #expect(saved.events.isEmpty)
    #expect(saved.commands.isEmpty)
  }

  @Test
  func clientGetsSameResultAndNumberForSameIDEvenAfterRestart() async throws {
    let handler = SayHandler()
    let id = UUID()
    var replies: [CommandAccepted<Say.Result>] = []
    for _ in 1...2 {
      replies += try await withSayingDaemon(handler) { port in
        let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
        let replies = [try await client.send(Say(text: "hi"), id: id), try await client.send(Say(text: "hi"), id: id)]
        _ = try await client.send(Say(text: "another"))
        return replies
      }
    }
    expectNoDifference(replies, Array(repeating: CommandAccepted(result: Say.Result(runs: 1), lastEvent: 1), count: 4))
    #expect(handler.runs.count == 3)
  }

  @Test
  func clientGetsNoNumberForCommandWithoutEvents() async throws {
    let reply = try await withSayingDaemon { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      _ = try await client.send(Say(text: "hi"))
      return try await client.send(Listen())
    }
    expectNoDifference(reply, CommandAccepted(result: "silence", lastEvent: nil))
  }

  @Test
  func clientThrowsRefusalWithCodeAndMessage() async throws {
    try await withSayingDaemon { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      await #expect(throws: DaemonClientError.refused(code: ErrorCode(rawValue: "tooLoud"), message: "Not so loud.")) {
        try await client.send(Say(text: "", refuses: true))
      }
    }
    expectNoDifference(try savedRecords().commands.map(\.lastEvent), [nil])
  }

  @Test
  func permanentSizeRefusalIsSavedWhileOversizedEventFailsRetryably() async throws {
    let code = ErrorCode(rawValue: "tooLarge")
    let refusal = CommandRefusal(code: code, message: "Shorten the text.")
    let refusing = SayHandler(onHandle: { _ in throw refusal })
    let refusedID = UUID()
    try await withSayingDaemon(refusing) { port in
      let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      for _ in 1...2 {
        await #expect(throws: DaemonClientError.refused(code: code, message: refusal.message)) {
          try await client.send(Say(text: "too long"), id: refusedID)
        }
        #expect(refusing.runs.count == 1)
      }
    }
    let saved = try savedRecords()
    #expect(saved.events.isEmpty)
    #expect(saved.commands.count == 1)
    let record = try #require(saved.commands.first)
    #expect(record.commandID == refusedID.uuidString)
    #expect(record.lastEvent == nil)
    let outcome = try JSONDecoder().decode(CommandOutcome<Say.Result>.self, from: Data(record.outcome.utf8))
    guard case .refusal(let savedRefusal) = outcome else {
      Issue.record("Expected a saved refusal.")
      return
    }
    #expect(savedRefusal == refusal)

    let overflowing = OversizedEventHandler()
    let retryID = UUID()
    let error = DaemonClientError.refused(
      code: .commandFailed,
      message: "The command failed and changed nothing. The daemon's log has the reason."
    )
    try await withKnownIssue {
      try await withDaemon(databaseFile: file, eventTypes: [Said.self], commandHandlers: [overflowing]) { port in
        let client = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
        for attempt in 1...2 {
          await #expect(throws: error) {
            try await client.send(Say(text: "expand"), id: retryID)
          }
          #expect(overflowing.runs.count == attempt)
        }
      }
    } matching: {
      $0.description.contains("The payload of a test.said event is")
    }
    let afterRetry = try savedRecords()
    #expect(afterRetry.events.isEmpty)
    expectNoDifference(afterRetry.commands, [record])
  }

  @Test
  func droppedConnectionFailsCommandWithoutSendingItAgain() async throws {
    let server = try DroppingServer()
    let client = try await DaemonClient(settings: ConnectionSettings(port: server.start(), token: testToken))
    await #expect(throws: DaemonClientError.disconnected) { try await client.send(Say(text: "hi")) }
    #expect(server.receivedMessages == 1)
  }

  @Test
  func workAfterCommitOutlivesConnection() async throws {
    let (disconnected, disconnect) = AsyncStream<Void>.makeStream()
    let (finished, finish) = AsyncStream<Bool>.makeStream()
    let handler = SayHandler(onCommit: {
      Task {
        for await _ in disconnected {}
        finish.yield(Task.isCancelled)
      }
    })
    try await withSayingDaemon(handler) { port in
      let observer = try await DaemonClient(settings: ConnectionSettings(port: port, token: testToken))
      _ = try await withClient(port) { try await $0.send(Say(text: "hi"), id: "c1") }
      while try await observer.status().clients > 1 {
        try await Task.sleep(for: .milliseconds(5))
      }
      disconnect.finish()
      #expect(await finished.first { _ in true } == false)
    }
  }

  private func withSayingDaemon<Result: Sendable>(
    _ handler: SayHandler = SayHandler(),
    logger: Logger = noOpLogger,
    _ body: (Int) async throws -> Result
  ) async throws -> Result {
    try await withDaemon(databaseFile: file, eventTypes: [Said.self], commandHandlers: [handler, ListenHandler()], logger: logger, body)
  }

  private func withClient<Result>(_ port: Int, _ body: (URLSessionWebSocketTask) async throws -> Result) async throws -> Result {
    let client = URLSession.shared.webSocketTask(with: request(path: "/client", port: port, authorization: "Bearer correct-token"))
    client.resume()
    defer { client.cancel(with: .normalClosure, reason: nil) }
    return try await body(client)
  }

  private func savedRecords() throws -> (events: [EventRecord], commands: [CommandRecord]) {
    let database = try DaemonDatabase(file: file)
    defer { try? database.close() }
    return try database.writer.read { (try EventRecord.all.fetchAll($0), try CommandRecord.all.fetchAll($0)) }
  }
}

extension URLSessionWebSocketTask {
  fileprivate func send(_ command: Say, id: String) async throws -> String {
    let featureCommand = ClientCommand.FeatureCommand(name: Say.name, content: try JSONValue(encoding: command))
    let request = ClientRequest.command(.init(id: id, command: .featureCommand(featureCommand)))
    return try await exchange(String(decoding: JSONEncoder().encode(request), as: UTF8.self))
  }

  /// Returns the reply with its keys sorted.
  fileprivate func exchange(_ request: String) async throws -> String {
    try await send(.string(request))
    guard case .string(let text) = try await receive() else { throw URLError(.cannotParseResponse) }
    let encoder = JSONEncoder()
    encoder.outputFormatting = .sortedKeys
    return String(decoding: try encoder.encode(JSONValue(parsing: Data(text.utf8))), as: UTF8.self)
  }
}

private struct Listen: DaemonCommand {
  typealias Result = String
  static let name = "test.listen"
}

private struct ListenHandler: CommandHandler {
  func handle(_ command: Listen, in transaction: EventTransaction) throws -> String { "silence" }
}

private struct OversizedEventHandler: CommandHandler {
  let runs = RunCounter()

  func handle(_ command: Say, in transaction: EventTransaction) throws -> Say.Result {
    let count = runs.increment()
    try transaction.append(Said(text: command.text))
    try transaction.append(Said(text: String(repeating: "a", count: EventLog.maxPayloadSize)))
    return Say.Result(runs: count)
  }
}

private struct Breakage: Error {
  var detail: String
}
