import ACP
import Dependencies
import Foundation
import os
import Store
import Synchronization

/// One Session's agent process: started from an Agent profile, taken through the handshake, the
/// capability check and `session/new` — or, for a Session the agent opened before, `session/resume` or
/// `session/load` — and put on its Phase's model, Effort and Fast mode, then kept for the Session's later
/// Turns, one `session/prompt` each.
final class AgentConnection: Sendable {
    /// The agent's own id for the Session, from `session/new` or as reopened.
    let agentSessionID: SessionId
    /// What Hercules added to the process's environment when it started.
    let environment: AgentEnvironment
    private let running: Running
    /// Called when the agent fails a prompt in a way that disconnects its Agent profile.
    private let disconnect: @Sendable (DisconnectReason) -> Void

    private init(
        agentSessionID: SessionId,
        environment: AgentEnvironment,
        running: Running,
        disconnect: @escaping @Sendable (DisconnectReason) -> Void
    ) {
        self.agentSessionID = agentSessionID
        self.environment = environment
        self.running = running
        self.disconnect = disconnect
    }

    /// Starts the agent `profile` launches, with `environment` added to its own, and opens a Session on it:
    /// `cwd` is the worktree, and `additionalDirectories` and `mcpServers` are the Session's. The
    /// directories are sent even to an agent that doesn't advertise taking them — Grok takes them
    /// regardless — and that is logged. With
    /// `reopening`, the agent's own id for a Session it opened before, that Session is reopened instead of a
    /// new one. Either way the Session is put on `choice`'s model, then its Effort, then its Fast mode,
    /// before the prompt that follows — see ``PhaseConfigOption`` — and a `nil` value leaves the agent's
    /// default; the choice's profile plays no part. The agent's permission requests are answered by `mode`
    /// and logged against `sessionID`. Once this returns the process is running and waiting for a prompt; if
    /// it throws, the process is gone.
    ///
    /// `disconnect` is called, before the error is thrown, when the agent fails in a way that says the
    /// profile no longer works as saved — see ``ConnectionStep/disconnectReason(for:)`` — here or in a
    /// later ``prompt(_:projection:stopGrace:clock:)``. It isn't called for a stopped start or Turn.
    static func open(
        profile: AgentProfile,
        environment: AgentEnvironment,
        sessionID: Session.ID,
        mode: AgentMode,
        worktree: URL,
        additionalDirectories: [URL],
        mcpServers: [MCPServer],
        reopening reopenedSessionID: SessionId? = nil,
        choice: PhaseAgentChoice = PhaseAgentChoice(),
        shutdownGrace: Duration,
        handshakeTimeout: Duration = AgentHandshake.defaultTimeout,
        disconnect: @escaping @Sendable (DisconnectReason) -> Void = { _ in }
    ) async throws -> AgentConnection {
        let process = try profile.launch
            .process(adding: environment, workingDirectory: worktree, shutdownGrace: shutdownGrace)
            .mapError(\.agentError).get()

        let running = try await Running.start(process, sessionID: sessionID, mode: mode)

        let capabilities: AgentCapabilities?
        do {
            capabilities = try await AgentHandshake.initialize(running.connection, timeout: handshakeTimeout)
                .agentCapabilities
        } catch {
            let stderrTail = await running.stop()
            if Task.isCancelled { throw AgentError.cancelled }
            let reason = AgentHandshake.reason(for: error, timeout: handshakeTimeout)
            throw AgentError.handshakeFailed(reason: reason, stderrTail: stderrTail)
        }

        let missing = AgentCapability.missing(from: capabilities)
        guard missing.isEmpty else {
            await running.stop()
            throw AgentError.missingCapabilities(missing)
        }

        // Extra directories go to every agent: one that doesn't advertise them may take them anyway, as
        // Grok does, and one that ignores them still reaches them by absolute path.
        let advertisesDirectories = capabilities?.sessionCapabilities?.additionalDirectories != nil
        let directories = additionalDirectories.isEmpty ? nil : additionalDirectories.map(\.path)
        let servers = mcpServers.map(McpServer.init)
        let agentSessionID: SessionId
        // The opened Session's config options, which name the id each of its options is set by.
        let configOptions: [SessionConfigOption]?
        do {
            if let reopenedSessionID {
                configOptions = try await reopen(
                    reopenedSessionID,
                    on: running.connection,
                    resumable: capabilities?.sessionCapabilities?.resume != nil,
                    cwd: worktree.path,
                    additionalDirectories: directories,
                    mcpServers: servers
                )
                agentSessionID = reopenedSessionID
            } else {
                let response = try await running.connection.request(
                    ACPMethod.Agent.sessionNew,
                    params: NewSessionRequest(cwd: worktree.path, additionalDirectories: directories, mcpServers: servers),
                    as: NewSessionResponse.self
                )
                agentSessionID = response.sessionId
                configOptions = response.configOptions
            }
        } catch {
            let stderrTail = await running.stop()
            if Task.isCancelled { throw AgentError.cancelled }
            if reopenedSessionID == nil {
                if let reason = ConnectionStep.open.disconnectReason(for: error) { disconnect(reason) }
                throw AgentError.sessionNotCreated(reason: ConnectionStep.open.reason(for: error), stderrTail: stderrTail)
            } else {
                throw AgentError.sessionNotReopened(reason: ConnectionStep.reopen.reason(for: error), stderrTail: stderrTail)
            }
        }
        if !advertisesDirectories, !additionalDirectories.isEmpty {
            @Dependency(\.unadvertisedDirectoriesLog) var unadvertisedDirectoriesLog
            unadvertisedDirectoriesLog.record(UnadvertisedDirectories(
                sessionID: sessionID, profile: profile.name, directories: additionalDirectories
            ))
        }

        // Each value is checked against the latest answer: putting the Session on a model can change
        // the options it offers.
        var offered = configOptions ?? []
        for (option, value) in PhaseConfigOption.chosen(in: choice) {
            do {
                offered = try await set(option, to: value, of: agentSessionID, offered: offered, on: running.connection)
            } catch is OptionNotOffered {
                await running.stop()
                if Task.isCancelled { throw AgentError.cancelled }
                throw option.unavailable(value, profile: profile.name)
            } catch {
                let stderrTail = await running.stop()
                if Task.isCancelled { throw AgentError.cancelled }
                if let reason = option.step.disconnectReason(for: error) { disconnect(reason) }
                throw option.refused(value, reason: option.step.reason(for: error), stderrTail: stderrTail)
            }
        }

        return AgentConnection(
            agentSessionID: agentSessionID, environment: environment, running: running, disconnect: disconnect
        )
    }

    /// Sets the agent's Session `id`'s `option` to `value` with `session/set_config_option`, naming the
    /// option as `configOptions` — the agent's latest answer about the Session — reports it. Throws
    /// ``OptionNotOffered`` when the agent offers no such option, or none with that value, without asking
    /// it, and the request's error when the agent refuses. Returns the config options the agent answers
    /// with, which can differ by model. Connecting a profile sets options the same way.
    @discardableResult
    static func set(
        _ option: PhaseConfigOption,
        to value: String,
        of id: SessionId,
        offered configOptions: [SessionConfigOption],
        on connection: JSONRPCConnection
    ) async throws -> [SessionConfigOption] {
        guard let select = option.select(in: configOptions), select.choices.offers(value) else {
            throw OptionNotOffered()
        }
        return try await connection.request(
            ACPMethod.Agent.sessionSetConfigOption,
            params: SetSessionConfigOptionRequest(
                sessionId: id,
                configId: select.id,
                variant: .valueId(.init(value: value))
            ),
            as: SetSessionConfigOptionResponse.self
        ).configOptions
    }

    /// The agent's latest answer about the Session doesn't offer the value asked for.
    struct OptionNotOffered: Error {}

    /// Reopens the agent's Session `id` with `session/resume` when the agent offers it, and `session/load`
    /// otherwise — the capability check has made sure it offers one of them — and returns the config
    /// options the agent answers with.
    ///
    /// `session/load` replays the Session's history as `session/update`s before it answers. No Turn is
    /// under way to route them to, so they are dropped: the Workflow database already holds the
    /// Transcript, and reopening a Session mustn't write it twice.
    private static func reopen(
        _ id: SessionId,
        on connection: JSONRPCConnection,
        resumable: Bool,
        cwd: String,
        additionalDirectories: [String]?,
        mcpServers: [McpServer]
    ) async throws -> [SessionConfigOption]? {
        if resumable {
            try await connection.request(
                ACPMethod.Agent.sessionResume,
                params: ResumeSessionRequest(
                    sessionId: id,
                    cwd: cwd,
                    additionalDirectories: additionalDirectories,
                    mcpServers: mcpServers
                ),
                as: ResumeSessionResponse.self
            ).configOptions
        } else {
            try await connection.request(
                ACPMethod.Agent.sessionLoad,
                params: LoadSessionRequest(
                    mcpServers: mcpServers,
                    cwd: cwd,
                    additionalDirectories: additionalDirectories,
                    sessionId: id
                ),
                as: LoadSessionResponse.self
            ).configOptions
        }
    }

    /// Runs one Turn: sends `prompt` and projects the Session's updates into `projection` until the
    /// agent answers with its stop reason.
    ///
    /// Cancelling the calling task stops the Turn: `session/cancel` goes to the agent, which is given
    /// `stopGrace` on `clock` to answer the prompt — with the `cancelled` stop reason, as ACP asks — and
    /// keeps its process when it does. An agent that doesn't answer in time is killed, and this throws
    /// ``AgentError/cancelled`` once it is gone. An agent that exits or breaks the protocol fails the
    /// Turn with a matching ``AgentError``, and its process is gone then too. A prompt the agent answers
    /// with an error leaves the process running.
    func prompt(
        _ prompt: [ContentBlock],
        projection: TranscriptProjection,
        stopGrace: Duration,
        clock: any Clock<Duration>
    ) async throws -> StopReason {
        running.updates.route(agentSessionID, to: projection)
        defer { running.updates.stopRouting() }
        // Unstructured, so cancelling the caller doesn't abandon the request: a stopped Turn still ends
        // on the agent's answer to it.
        let request = Task { [connection = running.connection, agentSessionID] in
            try await connection.request(
                ACPMethod.Agent.sessionPrompt,
                params: PromptRequest(sessionId: agentSessionID, prompt: prompt),
                as: PromptResponse.self
            ).stopReason
        }
        let stop = TurnStop()
        let result = await withTaskCancellationHandler {
            await request.result
        } onCancel: { [connection = running.connection, process = running.process, agentSessionID] in
            stop.begin {
                try? await connection.notify(ACPMethod.Agent.sessionCancel, params: CancelNotification(sessionId: agentSessionID))
                // Cancelled when the agent answers in time.
                do { try await clock.sleep(for: stopGrace) } catch { return }
                process.cancel()
            }
        }
        stop.end()

        do {
            return try result.get()
        } catch {
            switch error {
            case JSONRPCConnectionError.malformedMessage(let line):
                await running.stop()
                throw AgentError.malformedMessage(line: line)
            case is JSONRPCConnectionError:
                let stderrTail = await running.stop()
                // A stopped Turn whose agent was killed ends here too, as an exit.
                if Task.isCancelled { throw AgentError.cancelled }
                throw AgentError.agentExited(stderrTail: stderrTail)
            case let error as JSONRPCError:
                // A stopped Turn the agent answers with an error rather than the `cancelled` stop reason.
                if Task.isCancelled { throw AgentError.cancelled }
                if let reason = ConnectionStep.prompt.disconnectReason(for: error) { disconnect(reason) }
                throw AgentError.turnFailed(message: error.message)
            case is DecodingError:
                throw AgentError.turnFailed(message: "The agent's answer to the prompt isn't valid ACP.")
            default:
                throw error
            }
        }
    }

    /// Closes the agent's input and waits for it to exit, escalating to signals after the shutdown
    /// grace.
    func close() async {
        await running.stop()
    }
}

extension AgentConnection {
    /// A launched agent process and the connection to it.
    fileprivate struct Running: Sendable {
        var connection: JSONRPCConnection
        var process: Task<Void, any Error>
        var stderr: StderrTail
        var closeSink: AsyncStream<Void>.Continuation
        var updates: UpdateRouter

        /// Launches `process` and keeps it running, with its connection open, until ``stop()`` or until
        /// `process` is cancelled.
        static func start(_ agent: AgentProcess, sessionID: Session.ID, mode: AgentMode) async throws -> Running {
            @Dependency(\.permissionLog) var permissionLog
            let stderr = StderrTail()
            let updates = UpdateRouter()
            let (closed, closeSink) = AsyncStream<Void>.makeStream()
            let (connections, connectionSink) = AsyncStream<JSONRPCConnection>.makeStream()
            let process = Task {
                defer { connectionSink.finish() }
                try await agent.withConnection(
                    handlingRequests: {
                        try PermissionAnswer.answer(
                            $0, mode: mode, sessionID: sessionID, log: permissionLog,
                            recordVerdict: updates.recordPermission
                        )
                    },
                    handlingNotifications: { updates.receive($0) },
                    stderr: stderr
                ) { connection in
                    connectionSink.yield(connection)
                    // Ends when the input is closed, or when this task is cancelled.
                    for await _ in closed {}
                }
            }
            var iterator = connections.makeAsyncIterator()
            guard let connection = await iterator.next() else {
                // Cancelled while waiting: nothing else ends the process, so it's taken down here.
                if Task.isCancelled {
                    closeSink.finish()
                    process.cancel()
                    _ = await process.result
                    throw AgentError.cancelled
                }
                // The process never started; its task carries the reason.
                let reason = if case .failure(let error) = await process.result {
                    "The agent couldn't be started: \(error.localizedDescription)"
                } else {
                    "The agent couldn't be started."
                }
                throw AgentError.handshakeFailed(reason: reason, stderrTail: stderr.text)
            }
            return Running(connection: connection, process: process, stderr: stderr, closeSink: closeSink, updates: updates)
        }

        /// Closes the agent's input and waits for the process to end. Returns the end of what it wrote to
        /// stderr.
        @discardableResult
        func stop() async -> String {
            closeSink.finish()
            _ = await process.result
            return stderr.text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }
}

/// The stop of one Turn: begun at most once, when the Turn's task is cancelled, and called off when the
/// prompt comes back — so a Turn that has already ended is never stopped, and a stop the agent answered in
/// time never goes on to kill it.
private final class TurnStop: Sendable {
    private enum State {
        case running
        case stopping(Task<Void, Never>)
        case ended
    }

    private let state = Mutex(State.running)

    /// Starts `stop` unless the Turn has already ended.
    func begin(_ stop: @escaping @Sendable () async -> Void) {
        state.withLock { state in
            guard case .running = state else { return }
            state = .stopping(Task(operation: stop))
        }
    }

    /// The prompt has come back: calls off a stop under way.
    func end() {
        state.withLock { state in
            if case .stopping(let task) = state { task.cancel() }
            state = .ended
        }
    }
}

/// Sends a Session's `session/update` notifications, and the verdicts on its permission requests, to the
/// Turn under way, if any. Those arriving between Turns have nowhere to go and are dropped.
private final class UpdateRouter: Sendable {
    private let target = Mutex<(agentSessionID: SessionId, projection: TranscriptProjection)?>(nil)

    func route(_ agentSessionID: SessionId, to projection: TranscriptProjection) {
        target.withLock { $0 = (agentSessionID, projection) }
    }

    func stopRouting() {
        target.withLock { $0 = nil }
    }

    func receive(_ notification: JSONRPCNotification) {
        guard
            notification.method == ACPMethod.Client.sessionUpdate,
            let update = try? notification.params?.decode(as: SessionNotification.self),
            let json = notification.params?["update"],
            let target = target.withLock({ $0 }),
            update.sessionId == target.agentSessionID
        else { return }
        target.projection.project(update.update, json: json)
    }

    func recordPermission(_ agentSessionID: SessionId, _ toolCallID: ToolCallId, _ permission: ToolCallPermission) {
        guard let target = target.withLock({ $0 }), agentSessionID == target.agentSessionID else { return }
        target.projection.recordPermission(permission, for: toolCallID)
    }
}

/// A config option of the agent's that a Phase agent choice sets each time a Session's agent starts, in
/// the order they are set: the model first, since what the others offer can depend on it.
enum PhaseConfigOption: CaseIterable, Sendable {
    case model
    case effort
    case fastMode

    /// The options `choice` sets, with their values, in order: those it leaves on the agent's default
    /// are skipped.
    static func chosen(in choice: PhaseAgentChoice) -> [(PhaseConfigOption, String)] {
        allCases.compactMap { option in option.value(in: choice).map { (option, $0) } }
    }

    /// The value `choice` asks for, or `nil` for the agent's default.
    func value(in choice: PhaseAgentChoice) -> String? {
        switch self {
        case .model: choice.model
        case .effort: choice.effort
        case .fastMode: choice.fastMode
        }
    }

    /// The option's name as a log line gives it.
    var name: String {
        switch self {
        case .model: "model"
        case .effort: "Effort"
        case .fastMode: "Fast mode"
        }
    }

    /// The agent's option among `configOptions`, or `nil` when it offers none.
    func select(in configOptions: [SessionConfigOption]) -> SelectConfigOption? {
        switch self {
        case .model: configOptions.modelOption
        case .effort: configOptions.effortOption
        case .fastMode: configOptions.fastModeOption
        }
    }

    /// The step setting the option.
    var step: ConnectionStep {
        switch self {
        case .model: .setModel
        case .effort: .setEffort
        case .fastMode: .setFastMode
        }
    }

    /// The error starting a Session of `profile` fails with when the agent doesn't offer `value`.
    func unavailable(_ value: String, profile: String) -> AgentError {
        switch self {
        case .model: .modelUnavailable(model: value, profile: profile)
        case .effort: .effortUnavailable(effort: value, profile: profile)
        case .fastMode: .fastModeUnavailable(fastMode: value, profile: profile)
        }
    }

    /// The error starting a Session fails with when the agent refuses `value`, for `reason`.
    func refused(_ value: String, reason: String, stderrTail: String) -> AgentError {
        switch self {
        case .model: .modelRefused(model: value, reason: reason, stderrTail: stderrTail)
        case .effort: .effortRefused(effort: value, reason: reason, stderrTail: stderrTail)
        case .fastMode: .fastModeRefused(fastMode: value, reason: reason, stderrTail: stderrTail)
        }
    }
}

/// A Session opened or reopened with extra directories on an agent that doesn't advertise taking them:
/// it may take them anyway, as Grok does, or ignore them and reach them by absolute path (ADR 0013).
struct UnadvertisedDirectories: Equatable, Sendable {
    var sessionID: Session.ID
    /// The Agent profile's name.
    var profile: String
    var directories: [URL]
}

/// Where Sessions opened with extra directories their agent doesn't advertise are recorded: the unified
/// log, under the `agent` category.
struct UnadvertisedDirectoriesLog: Sendable {
    var record: @Sendable (UnadvertisedDirectories) -> Void
}

extension UnadvertisedDirectoriesLog: DependencyKey {
    static let liveValue = UnadvertisedDirectoriesLog { opened in
        let logger = Logger(subsystem: "com.kerador.hercules", category: "agent")
        let directories = opened.directories.map(\.path).joined(separator: ", ")
        logger.info(
            "Session \(opened.sessionID.rawValue.uuidString, privacy: .public) opened on the Agent profile \(opened.profile, privacy: .public) with extra directories its agent doesn't advertise taking: \(directories, privacy: .public)"
        )
    }
    static let testValue = liveValue
}

extension DependencyValues {
    var unadvertisedDirectoriesLog: UnadvertisedDirectoriesLog {
        get { self[UnadvertisedDirectoriesLog.self] }
        set { self[UnadvertisedDirectoriesLog.self] = newValue }
    }
}

extension McpServer {
    /// One of Hercules's stdio MCP servers, for the agent to start.
    init(_ server: MCPServer) {
        self = .stdio(McpServerStdio(
            name: server.name,
            command: server.command,
            args: server.args,
            env: server.env.sorted { $0.key < $1.key }.map { EnvVariable(name: $0.key, value: $0.value) }
        ))
    }
}
