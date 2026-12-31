import Foundation
import HostProtocol
import Logging
import Synchronization

@testable import TitanDaemon

/// Launches no real process. The test takes the credentials and plays the host.
final class TestHostProvisioner: HostProvisioning {
  private let launches = AsyncStream<HostCredentials>.makeStream()
  private let launched = Mutex<[(credentials: HostCredentials, process: TestHostProcess)]>([])

  /// The credentials of every launch so far.
  var allCredentials: [HostCredentials] { launched.withLock { $0.map(\.credentials) } }
  var allProcesses: [TestHostProcess] { launched.withLock { $0.map(\.process) } }

  func process(for sessionID: String) -> TestHostProcess? {
    launched.withLock { $0.first { $0.credentials.sessionID == sessionID }?.process }
  }

  func launch(_ credentials: HostCredentials) async throws -> any RunningHost {
    let process = TestHostProcess()
    launched.withLock { $0.append((credentials, process)) }
    launches.continuation.yield(credentials)
    return process
  }

  /// Waits for the next session to need a host.
  func nextLaunch() async throws -> HostCredentials {
    for await credentials in launches.stream { return credentials }
    throw CancellationError()
  }
}

/// Exits when the test or the daemon says so. Its connection is a separate `TestHost`.
final class TestHostProcess: RunningHost {
  private let exited = AsyncStream<Never>.makeStream()
  private let finished: Task<Void, Never>
  private let howItExited = Mutex(HostExit?.none)

  init() {
    finished = Task { [stream = exited.stream] in for await _ in stream {} }
  }

  var isRunning: Bool { howItExited.withLock { $0 == nil } }

  func exit(_ exit: HostExit) {
    howItExited.withLock { $0 = $0 ?? exit }
    exited.continuation.finish()
  }

  func waitUntilExit() async -> HostExit {
    await finished.value
    return howItExited.withLock { $0! }
  }

  func stop() async {
    exit(.exited(code: 0))
  }
}

/// A host played by the test over a real WebSocket.
final class TestHost: Sendable {
  private let task: URLSessionWebSocketTask
  private let lastSeq = Mutex(0)

  init(port: Int, token: HostToken) {
    task = URLSession.shared.webSocketTask(with: request(path: "/host", port: port, authorization: "Bearer \(token.rawValue)"))
    task.resume()
  }

  func register(sessionID: String, protocolVersion: Int = HostProtocolConstants.protocolVersion) async throws {
    try await send(.register(.init(protocolVersion: protocolVersion, sessionId: sessionID)))
  }

  /// Registers and answers `startSession`.
  func start(sessionID: String) async throws {
    try await register(sessionID: sessionID)
    let start = try await nextCommand()
    guard case .startSession = start.command else { throw UnexpectedMessage() }
    try await send(.sessionStarted, answering: start)
  }

  func nextCommand() async throws -> DaemonMessage.Command {
    guard case .string(let text) = try await task.receive() else { throw UnexpectedMessage() }
    guard case .command(let command) = try JSONDecoder().decode(DaemonMessage.self, from: Data(text.utf8)) else { throw UnexpectedMessage() }
    return command
  }

  /// Waits for a prompt and returns its text with the command to answer.
  func nextPrompt() async throws -> (text: String, command: DaemonMessage.Command) {
    let command = try await nextCommand()
    guard case .sendPrompt(let prompt) = command.command else { throw UnexpectedMessage() }
    return (prompt.text, command)
  }

  func send(_ event: HostEvent, answering command: DaemonMessage.Command) async throws {
    let seq = lastSeq.withLock { seq in
      seq += 1
      return seq
    }
    try await send(.event(.init(seq: seq, commandId: command.id, event: event)))
  }

  func send(_ message: HostMessage) async throws {
    try await send(.string(String(decoding: JSONEncoder().encode(message), as: UTF8.self)))
  }

  func send(_ message: URLSessionWebSocketTask.Message) async throws {
    try await task.send(message)
  }

  /// Waits for the daemon to close the connection. Any other message is an error.
  func closure() async throws -> Closure {
    do {
      _ = try await task.receive()
    } catch {
      return Closure(code: task.closeCode.rawValue, reason: String(decoding: task.closeReason ?? Data(), as: UTF8.self))
    }
    throw UnexpectedMessage()
  }

  func close() {
    task.cancel(with: .normalClosure, reason: nil)
  }

  struct Closure: Hashable {
    var code: Int
    var reason: String
  }

  private struct UnexpectedMessage: Error {}
}

/// Collects every log line, at every level, with its metadata.
final class LogRecorder: Sendable {
  private let lines = Mutex<[String]>([])

  var text: String { lines.withLock { $0.joined(separator: "\n") } }

  var logger: Logger {
    Logger(label: "test") { _ in Handler(recorder: self) }
  }

  /// Runs until the suite's time limit if the text never appears in that many lines.
  func waitFor(_ text: String, lines count: Int = 1) async throws {
    while lines.withLock({ $0.count { $0.contains(text) } }) < count {
      try await Task.sleep(for: .milliseconds(5))
    }
  }

  private struct Handler: LogHandler {
    let recorder: LogRecorder
    var metadata: Logger.Metadata = [:]
    var logLevel = Logger.Level.trace

    subscript(metadataKey key: String) -> Logger.Metadata.Value? {
      get { metadata[key] }
      set { metadata[key] = newValue }
    }

    func log(event: LogEvent) {
      let metadata = metadata.merging(event.metadata ?? [:]) { _, new in new }
      recorder.lines.withLock { $0.append("\(event.level) \(event.message) \(metadata)") }
    }
  }
}
