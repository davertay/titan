import Dependencies
import Foundation
import HostProtocol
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
  private let lastSeq: Mutex<Int>
  private let receivedCommandIDs: Mutex<Set<String>>
  /// A receive that began during a ping. The next call to `receive` takes its message.
  private let pendingReceive = Mutex(Task<DaemonMessage, any Error>?.none)

  /// - Parameters:
  ///   - previous: The host's earlier connection, whose commands it ignores if they are repeated.
  ///   - lastSeq: The last event already sent, if it wasn't sent by `previous`.
  init(port: Int, token: HostToken, after previous: TestHost? = nil, lastSeq: Int = 0) {
    self.lastSeq = Mutex(previous?.lastSeq.withLock { $0 } ?? lastSeq)
    receivedCommandIDs = Mutex(previous?.receivedCommandIDs.withLock { $0 } ?? [])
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
    guard case .command(let command) = try await nextMessage() else { throw UnexpectedMessage() }
    return command
  }

  /// The `seq` in the daemon's answer to `register`. Call it before anything else that receives.
  func nextResume() async throws -> Int {
    guard case .resume(let resume) = try await receive() else { throw UnexpectedMessage() }
    return resume.seq
  }

  /// Skips repeated commands, `resume`, and acknowledgements and heartbeats, which can arrive at any time.
  private func nextMessage() async throws -> DaemonMessage {
    while true {
      switch try await receive() {
      case .resume, .acknowledgement, .heartbeat: continue
      case .command(let command) where !receivedCommandIDs.withLock({ $0.insert(command.id).inserted }): continue
      case let message: return message
      }
    }
  }

  private func receive() async throws -> DaemonMessage {
    if let pending = pendingReceive.withLock({ $0.take() }) { return try await pending.value }
    return try await Self.receive(from: task)
  }

  private static func receive(from task: URLSessionWebSocketTask) async throws -> DaemonMessage {
    guard case .string(let text) = try await task.receive() else { throw UnexpectedMessage() }
    return try JSONDecoder().decode(DaemonMessage.self, from: Data(text.utf8))
  }

  /// Advances the clock by this many heartbeats, and answers each one. Skips anything else that arrives.
  func exchangeHeartbeats(_ count: Int, on clock: TestClock<Duration>) async throws {
    for _ in 1...count {
      await clock.advance(by: HostConnection.heartbeatInterval)
      while try await receive() != .heartbeat {}
      try await send(.heartbeat)
      try await waitUntilRead()
    }
  }

  /// Waits until the daemon has read everything sent so far, because only then does it answer a ping. URLSession handles the
  /// answer only while something is receiving.
  private func waitUntilRead() async throws {
    pendingReceive.withLock { [task] in $0 = $0 ?? Task { try await Self.receive(from: task) } }
    try await task.sendPing()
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

  /// Waits for the daemon to close the connection. Any message that `nextMessage` doesn't skip is an error.
  func closure() async throws -> Closure {
    do {
      _ = try await nextMessage()
    } catch let error where !(error is UnexpectedMessage || error is DecodingError) {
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
