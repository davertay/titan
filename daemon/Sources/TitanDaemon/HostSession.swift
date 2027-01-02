import DaemonStore
import Dependencies
import HostProtocol
import Logging

/// A session run by the host that registers for it. It outlives the host's connections, and ends for good when the host
/// exits or stays away for too long.
actor HostSession: AgentSession {
  static let startLimit = Duration.seconds(15)
  /// How long a host can stay away after losing its connection, or after the daemon restarts.
  static let reconnectLimit = Duration.seconds(HostProtocolConstants.reconnectLimitMinutes * 60)
  /// How long events collect before they are saved together. Each commit can wait for a disk flush.
  static let saveInterval = Duration.milliseconds(100)

  private enum State {
    case waitingForHost
    case starting(commandID: String)
    case idle
    /// A restored turn has no stream, because its client is gone.
    case runningTurn(commandID: String, AsyncThrowingStream<AgentEvent, any Error>.Continuation?)
    case ended(reason: String)
  }

  private enum Connection {
    case awaited
    case open(id: Int, messages: AsyncStream<DaemonMessage>.Continuation)
    /// The session is waiting for its host to come back. No `id` means that the connection was to an earlier daemon.
    case lost(id: Int?, limit: Task<Void, any Error>)
    case leftToNextDaemon
    case closed
  }

  nonisolated let id: String
  private let tokenHash: HostTokenHash
  private let store: any HostMessageSaving
  /// Must not count time asleep, or a host that was away when the Mac went to sleep has no time to return.
  nonisolated let clock: any Clock<Duration>
  /// Makes command IDs. A counter would repeat IDs after the daemon restarts, and the host would ignore those commands.
  private let uuid: UUIDGenerator
  /// Carries the session ID.
  nonisolated let logger: Logger
  /// Called once, before anyone waiting on the session learns that it ended.
  private let onEnd: @Sendable () -> Void
  private let starting = AsyncThrowingStream<Never, any Error>.makeStream()
  private var state = State.waitingForHost
  private var isSaved = false
  private var connection = Connection.awaited
  private var connectionCount = 0
  /// Saved commands without a saved final event, oldest first. A reconnected host gets them all again.
  private var unfinishedCommands: [DaemonMessage.Command] = []
  /// The `seq` of the newest event received, whether or not it is saved yet.
  private var lastSeq = 0
  private var lastSavedSeq = 0
  private var unsavedEvents: [HostMessage.Event] = []
  private var savingEvents: Task<Void, Never>?
  private var endWaiters: [CheckedContinuation<Void, Never>] = []
  private var startLimit: Task<Void, any Error>?
  private var launching: Task<Void, any Error>?
  private var savingSession: Task<Void, any Error>?
  private var removingSession: Task<Void, Never>?
  private var host: (any RunningHost)?
  private var stopping: Task<Void, Never>?

  /// A new session. Call `start` to launch its host.
  init(
    id: String,
    tokenHash: HostTokenHash,
    store: any HostMessageSaving,
    clock: any Clock<Duration>,
    uuid: UUIDGenerator,
    logger: Logger,
    onEnd: @escaping @Sendable () -> Void
  ) {
    self.id = id
    self.tokenHash = tokenHash
    self.store = store
    self.clock = clock
    self.uuid = uuid
    self.logger = logger.with(sessionID: id)
    self.onEnd = onEnd
  }

  /// Carries on with a saved session. Call `waitForReturn` instead of `start`.
  init(
    restoring saved: SavedHostSession,
    store: any HostMessageSaving,
    clock: any Clock<Duration>,
    uuid: UUIDGenerator,
    logger: Logger,
    onEnd: @escaping @Sendable () -> Void
  ) {
    id = saved.id
    tokenHash = saved.tokenHash
    self.store = store
    self.clock = clock
    self.uuid = uuid
    self.logger = logger.with(sessionID: saved.id)
    self.onEnd = onEnd
    isSaved = true
    lastSeq = saved.lastSeq
    lastSavedSeq = saved.lastSeq
    unfinishedCommands = saved.unfinishedCommands
    // An earlier turn can be unfinished too, if it ended just before the daemon could save that.
    let turn = saved.unfinishedCommands.last { if case .sendPrompt = $0.command { true } else { false } }
    state = turn.map { .runningTurn(commandID: $0.id, nil) } ?? .idle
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
    try await saveSession()
  }

  /// Gives the host of a restored session its time to return, from now. Does nothing if it already has.
  func waitForReturn() {
    guard case .awaited = connection else { return }
    logger.info("Waiting for the host of a restored session")
    loseConnection(nil, endReason: "The host didn't return within \(HostProtocolConstants.reconnectLimitMinutes) minutes of the daemon's restart.")
  }

  /// If the host is away, the prompt goes out when it returns.
  func send(_ prompt: String) async throws -> AsyncThrowingStream<AgentEvent, any Error> {
    switch state {
    case .idle: break
    case .waitingForHost, .starting, .runningTurn: throw AgentSessionError.busy
    case .ended(let reason): throw AgentSessionError.ended(reason: reason)
    }
    let (events, continuation) = AsyncThrowingStream<AgentEvent, any Error>.makeStream()
    let command = DaemonMessage.Command(id: uuid().uuidString, command: .sendPrompt(.init(text: prompt)))
    state = .runningTurn(commandID: command.id, continuation)
    await issue(command)
    // The daemon began to restart before the prompt was saved.
    if isLeft { continuation.finish(throwing: AgentSessionError.daemonRestarting) }
    return events
  }

  func leave(reason: String) async {
    if !isSaved { end(reason: reason) }
    if !hasEnded {
      logger.info("Leaving a session to the next daemon")
      closeConnection()
      connection = .leftToNextDaemon
      savingEvents?.cancel()
      await savingEvents?.value
    }
    // Saving can fail, and the host can exit meanwhile.
    if hasEnded { return await waitUntilEnded() }
    if case .runningTurn(let commandID, let turn) = state, unfinishedCommands.contains(where: { $0.id == commandID }) {
      turn?.finish(throwing: AgentSessionError.daemonRestarting)
    }
  }

  func waitUntilEnded() async {
    if !hasEnded { await withCheckedContinuation { endWaiters.append($0) } }
    // A launch in progress sets `stopping` only when it finishes.
    _ = await launching?.result
    await stopping?.value
    await savingEvents?.value
    await removingSession?.value
  }

  /// A client must not get the ID of a session that a restarted daemon wouldn't know.
  private func saveSession() async throws {
    if !hasEnded {
      let savingSession = Task { [store, id, tokenHash] in try await store.saveSession(id: id, tokenHash: tokenHash) }
      self.savingSession = savingSession
      do {
        try await savingSession.value
        isSaved = true
      } catch {
        logger.error("Can't save a session", metadata: ["reason": "\(error.localizedDescription)"])
        end(reason: "The daemon couldn't save the session.")
      }
    }
    if case .ended(let reason) = state { throw AgentSessionError.startFailed(reason: reason) }
  }

  private func removeSession() {
    removingSession = Task { [savingSession, store, id, logger] in
      _ = await savingSession?.result
      do {
        try await store.removeSession(id: id)
      } catch {
        logger.error("Can't remove an ended session", metadata: ["reason": "\(error.localizedDescription)"])
      }
    }
  }

  // MARK: - Host side

  /// Makes the caller's connection the session's only one, replacing any earlier one. `messages` finishes when the connection
  /// is replaced or the session ends. Returns an ID for the connection. A refusal leaves a session that has had a host as it is.
  func register(_ registration: HostMessage.Register, messages: AsyncStream<DaemonMessage>.Continuation) async throws(HostRefusal) -> Int {
    guard registration.protocolVersion == HostProtocolConstants.protocolVersion else {
      let refusal = HostRefusal.unsupportedVersion(registration.protocolVersion)
      if case .waitingForHost = state { end(reason: refusal.reason) }
      throw refusal
    }
    guard registration.sessionId == id else { throw .wrongSession }
    if hasEnded { throw .sessionEnded }
    if isLeft { throw .daemonRestarting }
    closeConnection()
    connectionCount += 1
    let connectionID = connectionCount
    connection = .open(id: connectionID, messages: messages)
    sendToHost(.resume(.init(seq: lastSavedSeq)))
    if case .waitingForHost = state {
      let command = DaemonMessage.Command(id: uuid().uuidString, command: .startSession)
      state = .starting(commandID: command.id)
      await issue(command)
    } else {
      logger.info("Host reconnected")
      for command in unfinishedCommands { sendToHost(.command(command)) }
    }
    return connectionID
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
    if savingEvents == nil { savingEvents = Task { await saveEvents() } }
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
      turn?.yield(.text(delta.text))
    case (.runningTurn(event.commandId, let turn), .turnEnd):
      state = .idle
      turn?.finish()
    case (.runningTurn(event.commandId, let turn), .error(let error)):
      state = .idle
      turn?.finish(throwing: AgentSessionError.turnFailed(reason: error.message))
    default:
      logIgnoredMessage()
    }
  }

  /// Waits for the host to come back. Does nothing if the connection was replaced or the session has ended.
  func connectionLost(_ connectionID: Int, reason: String) {
    guard isCurrent(connectionID) else { return }
    logger.warning("Lost a host's connection", metadata: ["reason": "\(reason)"])
    loseConnection(connectionID, endReason: "The host lost its connection and didn't reconnect within \(HostProtocolConstants.reconnectLimitMinutes) minutes.")
  }

  private func loseConnection(_ connectionID: Int?, endReason: String) {
    connection = .lost(
      id: connectionID,
      limit: clock.after(Self.reconnectLimit) { await self.failReconnect(after: connectionID, reason: endReason) }
    )
  }

  private func failReconnect(after connectionID: Int?, reason: String) {
    guard case .lost(connectionID, _) = connection else { return }
    end(reason: reason)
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
    savingEvents?.cancel()
    onEnd()
    removeSession()
    logger.info("Session ended", metadata: ["reason": "\(reason)"])
    closeConnection()
    connection = .closed
    starting.continuation.finish(throwing: AgentSessionError.startFailed(reason: reason))
    if case .runningTurn(_, let turn) = previous {
      turn?.finish(throwing: AgentSessionError.ended(reason: reason))
    }
    endWaiters.forEach { $0.resume() }
    endWaiters = []
  }

  var hasEnded: Bool {
    if case .ended = state { true } else { false }
  }

  private var isLeft: Bool {
    if case .leftToNextDaemon = connection { true } else { false }
  }

  private func closeConnection() {
    switch connection {
    case .open(_, let messages): messages.finish()
    case .lost(_, let limit): limit.cancel()
    case .awaited, .leftToNextDaemon, .closed: break
    }
  }

  /// Saves batches until none are left. Cancelling skips the wait before each batch, but still saves it.
  private func saveEvents() async {
    while !unsavedEvents.isEmpty {
      try? await clock.sleep(for: Self.saveInterval)
      let batch = unsavedEvents
      unsavedEvents = []
      do {
        try await store.save(batch, sessionID: id)
      } catch {
        logger.error("Can't save a host's events", metadata: ["reason": "\(error.localizedDescription)"])
        unsavedEvents = []
        end(reason: "The daemon couldn't save the host's events.")
        break
      }
      let finished = Set(batch.filter(\.event.isFinal).map(\.commandId))
      unfinishedCommands.removeAll { finished.contains($0.id) }
      if let last = batch.last {
        lastSavedSeq = last.seq
        sendToHost(.acknowledgement(.init(seq: last.seq)))
      }
    }
    savingEvents = nil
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

  /// Saves the command, then sends it. A command that can't be sent yet goes out when the host registers again.
  func issue(_ command: DaemonMessage.Command) async {
    do {
      try await store.save(command, sessionID: id)
    } catch {
      logger.error("Can't save a command for a host", metadata: ["reason": "\(error.localizedDescription)"])
      return end(reason: "The daemon couldn't save a command for the host.")
    }
    unfinishedCommands.append(command)
    sendToHost(.command(command))
  }

  private func sendToHost(_ message: DaemonMessage) {
    if case .open(_, let messages) = connection { messages.yield(message) }
  }

  private func logIgnoredMessage() {
    logger.debug("Ignored an unknown or unexpected message from a host")
  }
}

extension Logger {
  fileprivate func with(sessionID: String) -> Logger {
    var logger = self
    logger[metadataKey: "session"] = "\(sessionID)"
    return logger
  }
}
