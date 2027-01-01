import HostProtocol
import Logging

/// A session run by the host that registers for it. It outlives the host's connections, and ends for good when the host
/// exits or stays away for too long.
actor HostSession: AgentSession {
  static let startLimit = Duration.seconds(15)
  /// How long a host can stay away after losing its connection.
  static let reconnectLimit = Duration.seconds(300)
  /// How long events collect before they are saved together. Each commit can wait for a disk flush.
  static let saveInterval = Duration.milliseconds(100)

  private enum State {
    case waitingForHost
    case starting(commandID: String)
    case idle
    case runningTurn(commandID: String, AsyncThrowingStream<AgentEvent, any Error>.Continuation)
    case ended(reason: String)
  }

  private enum Connection {
    case awaited
    case open(id: Int, messages: AsyncStream<DaemonMessage>.Continuation)
    /// The session is waiting for its host to come back.
    case lost(id: Int, limit: Task<Void, any Error>)
    /// The session's end closed it.
    case closed
  }

  nonisolated let id: String
  private let events: any HostEventSaving
  private let clock: any Clock<Duration>
  /// Carries the session ID.
  nonisolated let logger: Logger
  private let onEnd: @Sendable () -> Void
  private let starting = AsyncThrowingStream<Never, any Error>.makeStream()
  private var state = State.waitingForHost
  private var connection = Connection.awaited
  private var connectionCount = 0
  private var commandCount = 0
  /// The `seq` of the newest event received, whether or not it is saved yet.
  private var lastSeq = 0
  private var lastSavedSeq = 0
  private var unsavedEvents: [HostMessage.Event] = []
  /// Runs while there are unsaved events.
  private var saving: Task<Void, Never>?
  private var endWaiters: [CheckedContinuation<Void, Never>] = []
  private var startLimit: Task<Void, any Error>?
  private var launching: Task<Void, any Error>?
  private var host: (any RunningHost)?
  private var stopping: Task<Void, Never>?

  /// - Parameters:
  ///   - clock: Must not count time asleep, or a host that was away when the Mac went to sleep has no time to return.
  ///   - onEnd: Called once, before anyone waiting on the session learns that it ended.
  init(id: String, events: any HostEventSaving, clock: any Clock<Duration>, logger: Logger, onEnd: @escaping @Sendable () -> Void) {
    self.id = id
    self.events = events
    self.clock = clock
    var logger = logger
    logger[metadataKey: "session"] = "\(id)"
    self.logger = logger
    self.onEnd = onEnd
  }

  /// Launches the host and waits until the session is ready for prompts. Throws if it ends before that. Call this only once.
  /// Launches nothing if the session has already ended.
  func start(launch: @escaping @Sendable () async throws -> any RunningHost) async throws {
    if !hasEnded {
      startLimit = clock.after(Self.startLimit) { await self.failStart() }
      let launching = Task { watch(try await launch()) }
      self.launching = launching
      try await launching.value
    }
    for try await _ in starting.stream {}
    try Task.checkCancellation()
  }

  /// Also refuses a prompt as busy while the host is away.
  func send(_ prompt: String) throws -> AsyncThrowingStream<AgentEvent, any Error> {
    switch state {
    case .idle: guard case .open = connection else { throw AgentSessionError.busy }
    case .waitingForHost, .starting, .runningTurn: throw AgentSessionError.busy
    case .ended(let reason): throw AgentSessionError.ended(reason: reason)
    }
    let (events, continuation) = AsyncThrowingStream<AgentEvent, any Error>.makeStream()
    state = .runningTurn(commandID: issue(.sendPrompt(.init(text: prompt))), continuation)
    return events
  }

  func waitUntilEnded() async {
    if !hasEnded { await withCheckedContinuation { endWaiters.append($0) } }
    // A launch in progress sets `stopping` only when it finishes.
    _ = await launching?.result
    await stopping?.value
    await saving?.value
  }

  // MARK: - Host side

  /// Makes the caller's connection the session's only one, replacing any earlier one. `messages` finishes when the connection
  /// is replaced or the session ends. Returns an ID for the connection. A refusal leaves a session that has had a host as it is.
  func register(_ registration: HostMessage.Register, messages: AsyncStream<DaemonMessage>.Continuation) throws(HostRefusal) -> Int {
    guard registration.protocolVersion == HostProtocolConstants.protocolVersion else {
      let refusal = HostRefusal.unsupportedVersion(registration.protocolVersion)
      if case .waitingForHost = state { end(reason: refusal.reason) }
      throw refusal
    }
    guard registration.sessionId == id else { throw .wrongSession }
    if hasEnded { throw .sessionEnded }
    closeConnection()
    connectionCount += 1
    connection = .open(id: connectionCount, messages: messages)
    sendToHost(.resume(.init(seq: lastSavedSeq)))
    if case .waitingForHost = state {
      state = .starting(commandID: issue(.startSession))
    } else {
      logger.info("Host reconnected")
    }
    return connectionCount
  }

  /// Whether this is the session's connection, and hasn't been replaced.
  func isCurrent(_ connectionID: Int) -> Bool {
    if case .open(connectionID, _) = connection { true } else { false }
  }

  /// Saves every new event, and acts on the ones that belong to the command in progress.
  func receive(_ message: HostMessage, from connectionID: Int) {
    guard isCurrent(connectionID), case .event(let event) = message, event.seq > lastSeq else {
      return logIgnoredMessage()
    }
    guard event.seq == lastSeq + 1 else {
      // Acknowledging a later event would claim that the missing one is saved.
      logger.warning("A host skipped an event", metadata: ["expected": "\(lastSeq + 1)", "received": "\(event.seq)"])
      return end(reason: "The host skipped an event.")
    }
    lastSeq = event.seq
    unsavedEvents.append(event)
    if saving == nil { saving = Task { await saveEvents() } }
    handle(event)
  }

  private func handle(_ event: HostMessage.Event) {
    switch (state, event.event) {
    case (.starting(event.commandId), .sessionStarted):
      state = .idle
      startLimit?.cancel()
      starting.continuation.finish()
    case (.starting(event.commandId), .error(let error)):
      end(reason: error.message)
    case (.runningTurn(event.commandId, let turn), .textDelta(let delta)):
      turn.yield(.text(delta.text))
    case (.runningTurn(event.commandId, let turn), .turnEnd):
      state = .idle
      turn.finish()
    case (.runningTurn(event.commandId, let turn), .error(let error)):
      state = .idle
      turn.finish(throwing: AgentSessionError.turnFailed(reason: error.message))
    default:
      logIgnoredMessage()
    }
  }

  /// Waits for the host to come back. Does nothing if the connection was replaced or the session has ended.
  func connectionLost(_ connectionID: Int, reason: String) {
    guard isCurrent(connectionID) else { return }
    logger.warning("Lost a host's connection", metadata: ["reason": "\(reason)"])
    connection = .lost(
      id: connectionID,
      limit: clock.after(Self.reconnectLimit) { await self.failReconnect(after: connectionID) }
    )
  }

  private func failReconnect(after connectionID: Int) {
    guard case .lost(connectionID, _) = connection else { return }
    end(reason: "The host lost its connection and didn't reconnect within \(Self.reconnectLimit.components.seconds / 60) minutes.")
  }

  /// Ends the session over what its host sent. Does nothing if the connection was replaced.
  func end(reason: String, from connectionID: Int) {
    if isCurrent(connectionID) { end(reason: reason) }
  }

  func end(reason: String) {
    if hasEnded { return }
    let previous = state
    state = .ended(reason: reason)
    startLimit?.cancel()
    stopHost()
    saving?.cancel()
    onEnd()
    logger.info("Session ended", metadata: ["reason": "\(reason)"])
    closeConnection()
    connection = .closed
    starting.continuation.finish(throwing: AgentSessionError.startFailed(reason: reason))
    if case .runningTurn(_, let turn) = previous {
      turn.finish(throwing: AgentSessionError.ended(reason: reason))
    }
    endWaiters.forEach { $0.resume() }
    endWaiters = []
  }

  var hasEnded: Bool {
    if case .ended = state { true } else { false }
  }

  private func closeConnection() {
    switch connection {
    case .open(_, let messages): messages.finish()
    case .lost(_, let limit): limit.cancel()
    case .awaited, .closed: break
    }
  }

  /// Saves batches until none are left. Cancelling skips the wait before each batch, but still saves it.
  private func saveEvents() async {
    while !unsavedEvents.isEmpty {
      try? await clock.sleep(for: Self.saveInterval)
      let batch = unsavedEvents
      unsavedEvents = []
      do {
        try await events.save(batch, sessionID: id)
      } catch {
        logger.error("Can't save a host's events", metadata: ["reason": "\(error.localizedDescription)"])
        unsavedEvents = []
        end(reason: "The daemon couldn't save the host's events.")
        break
      }
      if let last = batch.last {
        lastSavedSeq = last.seq
        sendToHost(.acknowledgement(.init(seq: last.seq)))
      }
    }
    saving = nil
  }

  private func watch(_ host: any RunningHost) {
    self.host = host
    // The session can end while its host is still being launched.
    if hasEnded { return stopHost() }
    Task {
      let exit = await host.waitUntilExit()
      logger.log(level: hasEnded ? .info : .warning, "Host exited", metadata: ["reason": "\(exit.reason)"])
      end(reason: exit.reason)
    }
  }

  private func stopHost() {
    guard let host else { return }
    stopping = Task { await host.stop() }
  }

  private func failStart() {
    let problem: String
    switch state {
    case .waitingForHost: problem = "didn't connect"
    case .starting: problem = "connected, but didn't start the session"
    case .idle, .runningTurn, .ended: return
    }
    end(reason: "The host \(problem) within \(Self.startLimit.components.seconds) seconds.")
  }

  func issue(_ command: HostCommand) -> String {
    commandCount += 1
    let commandID = "c\(commandCount)"
    sendToHost(.command(.init(id: commandID, command: command)))
    return commandID
  }

  private func sendToHost(_ message: DaemonMessage) {
    if case .open(_, let messages) = connection { messages.yield(message) }
  }

  private func logIgnoredMessage() {
    logger.debug("Ignored an unknown or unexpected message from a host")
  }
}
