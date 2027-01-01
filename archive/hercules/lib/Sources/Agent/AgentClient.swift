import ACP
import Dependencies
import DependenciesMacros
import Foundation
import os
import Skills
import SQLiteData
import Store

@DependencyClient
public struct AgentClient: Sendable {
    public var start: @Sendable (StartRequest) async throws -> Session
    public var send: @Sendable (SendRequest) async throws -> Session
    /// Closes the agent processes of a Workflow's Sessions, given its id — each once its Turn ends, if
    /// one is under way. A closed Session reconnects on its next Turn.
    public var closeWorkflow: @Sendable (_ workflowID: UUID) async -> Void
    /// Closes one Session's agent process, given its id — at once when it is idle, or once its Turn ends
    /// if one is under way. A closed Session reconnects on its next Turn.
    public var closeSession: @Sendable (_ sessionID: Session.ID) async -> Void
    /// The Sessions with a Turn under way, now and on every change — the same state that refuses a second
    /// Turn with ``AgentError/sessionBusy(id:)``, so a surface can lock its controls exactly when a send
    /// would be refused, whichever engine's Turn is holding the Session. In memory, so a crash can't
    /// leave a Session reading busy.
    public var busySessions: @Sendable () -> AsyncStream<Set<Session.ID>> = { AsyncStream { $0.finish() } }
}

extension AgentClient: DependencyKey {
    public static let liveValue: AgentClient = {
        let impl = LiveAgentClient()
        return AgentClient(
            start: { try await impl.start($0) },
            send: { try await impl.send($0) },
            closeWorkflow: { await impl.closeWorkflow($0) },
            closeSession: { await impl.closeSession($0) },
            busySessions: { impl.busySessions() }
        )
    }()

    /// Unimplemented: a test that runs a Turn supplies `start` or `send` itself. `busySessions` reports no
    /// busy Session without complaint, since every Chat observes it from construction — including in
    /// tests that never run a Turn.
    public static var testValue: AgentClient {
        var client = AgentClient()
        client.busySessions = { AsyncStream { $0.finish() } }
        return client
    }
}

extension DependencyValues {
    public var agentClient: AgentClient {
        get { self[AgentClient.self] }
        set { self[AgentClient.self] = newValue }
    }
}

/// The connection manager: one agent process per Session, started from the Phase's Agent profile on the
/// Session's first Turn and kept for its later ones. Each Turn is one `session/prompt`. A Session whose
/// process is gone — the app restarted, the agent crashed, the process was closed — gets a fresh one on
/// its next Turn, which reopens the agent's side of the Session.
///
/// Processes come down when nothing needs them: one whose Turn was unattended as soon as that Turn
/// ends, one whose Turn was attended after ``chatIdleTimeout`` without another, a Workflow's when its
/// window closes, and a Session's when the surface it was opened in is dismissed.
final class LiveAgentClient: Sendable {
    /// How long a process is kept after an attended Turn, without another, before it is closed.
    static let chatIdleTimeout: Duration = .seconds(10 * 60)
    /// How long a stopped Turn's agent is given to answer `session/cancel` before it is killed.
    static let stopGrace: Duration = .seconds(3)
    private static let logger = Logger(subsystem: "com.kerador.hercules", category: "agent")

    private let state = OSAllocatedUnfairLock(initialState: State())

    private struct State {
        /// Sessions with a Turn under way.
        var busy: Set<Session.ID> = [] {
            didSet {
                guard busy != oldValue else { return }
                for observer in busyObservers.values { observer.yield(busy) }
            }
        }
        var connections: [Session.ID: Connected] = [:]
        /// The streams handed out by ``busySessions()``, each fed every change to ``busy``.
        var busyObservers: [UUID: AsyncStream<Set<Session.ID>>.Continuation] = [:]
    }

    /// A stream of the busy Sessions: the current set first, then the set again on every change.
    func busySessions() -> AsyncStream<Set<Session.ID>> {
        let (stream, continuation) = AsyncStream.makeStream(
            of: Set<Session.ID>.self, bufferingPolicy: .bufferingNewest(1)
        )
        let id = UUID()
        continuation.onTermination = { [weak self] _ in
            self?.state.withLock { _ = $0.busyObservers.removeValue(forKey: id) }
        }
        state.withLock { state in
            state.busyObservers[id] = continuation
            continuation.yield(state.busy)
        }
        return stream
    }

    /// A Session's running process.
    private struct Connected {
        var connection: AgentConnection
        var workflowID: UUID
        /// Asked to close while a Turn was under way; it closes when the Turn ends.
        var closeAfterTurn = false
        /// Closes the process once the Session has gone ``chatIdleTimeout`` without a Turn.
        var idleClose: Task<Void, Never>?
    }

    /// Marks the Session busy for the duration of `body`, throwing `AgentError.sessionBusy` when it
    /// already is — one Turn per Session at a time, whichever surface asks. Once `body` is done, the
    /// Session's process is closed if its Turn was unattended or it was asked to close meanwhile, and
    /// otherwise left to close after ``chatIdleTimeout``: someone watching an attended Turn is likely to
    /// send another, which shouldn't pay for a fresh process and a reopened Session.
    private func withBusySession<T: Sendable>(
        _ id: Session.ID, attended: Bool, _ body: () async throws -> T
    ) async throws -> T {
        @Dependency(\.continuousClock) var clock

        let alreadyBusy = state.withLock { state -> Bool in
            guard state.busy.insert(id).inserted else { return true }
            state.connections[id]?.idleClose?.cancel()
            state.connections[id]?.idleClose = nil
            return false
        }
        if alreadyBusy { throw AgentError.sessionBusy(id: id) }

        let result: Result<T, any Error>
        do {
            result = .success(try await body())
        } catch {
            result = .failure(error)
        }

        let closing = state.withLock { state -> AgentConnection? in
            state.busy.remove(id)
            guard let connected = state.connections[id] else { return nil }
            if attended && !connected.closeAfterTurn {
                state.connections[id]?.idleClose = Task { [weak self, clock] in
                    do { try await clock.sleep(for: Self.chatIdleTimeout) } catch { return }
                    await self?.closeIdle(id)
                }
                return nil
            }
            state.connections[id] = nil
            return connected.connection
        }
        await closing?.close()
        return try result.get()
    }

    /// Closes the Session's process after its idle timeout, unless a Turn has started since.
    private func closeIdle(_ id: Session.ID) async {
        let idle = state.withLock { state -> AgentConnection? in
            // A Turn starting cancels the timeout, under this same lock.
            guard !Task.isCancelled, !state.busy.contains(id) else { return nil }
            return state.connections.removeValue(forKey: id)?.connection
        }
        await idle?.close()
    }

    /// Closes the Session's agent process, if it has one — once its Turn ends, if one is under way.
    func closeSession(_ id: Session.ID) async {
        await close { sessionID, _ in sessionID == id }
    }

    /// Closes the processes of every Session of the Workflow `workflowID`, each once its Turn ends if one
    /// is under way.
    func closeWorkflow(_ workflowID: UUID) async {
        await close { _, connected in connected.workflowID == workflowID }
    }

    private func close(where matches: @escaping @Sendable (Session.ID, Connected) -> Bool) async {
        let idle = state.withLock { state -> [AgentConnection] in
            var idle: [AgentConnection] = []
            for (id, connected) in state.connections where matches(id, connected) {
                if state.busy.contains(id) {
                    state.connections[id]?.closeAfterTurn = true
                } else {
                    connected.idleClose?.cancel()
                    state.connections[id] = nil
                    idle.append(connected.connection)
                }
            }
            return idle
        }
        await withTaskGroup(of: Void.self) { group in
            for connection in idle {
                group.addTask { await connection.close() }
            }
        }
    }

    /// Runs the Session's next Turn on its running process, or on a fresh one when it has none — or when
    /// what Hercules adds to an agent's environment has changed since its process started, say a GitHub
    /// token saved in Settings, so every Turn runs with the current one.
    func send(_ request: SendRequest) async throws -> Session {
        let session = request.session

        return try await withBusySession(session.id, attended: request.onQuestion != nil) {
            @Dependency(\.agentEnvironmentClient) var agentEnvironmentClient

            let environment = await agentEnvironmentClient.environment()
            let running = state.withLock { $0.connections[session.id]?.connection }
            let connection: AgentConnection
            if let running, running.environment == environment {
                connection = running
            } else {
                if let running {
                    state.withLock { _ = $0.connections.removeValue(forKey: session.id) }
                    await running.close()
                }
                connection = try await reconnect(
                    session,
                    environment: environment,
                    database: request.database,
                    inputs: request.inputs
                )
            }
            try await runTurn(
                on: connection,
                sessionID: session.id,
                database: request.database,
                prompt: request.prompt,
                origin: request.origin,
                inputs: request.inputs,
                skill: request.skill,
                switchedOnTool: request.switchedOnTool,
                onQuestion: request.onQuestion
            )
            return session
        }
    }

    func start(_ request: StartRequest) async throws -> Session {
        if let inputs = request.inputs {
            var isDir: ObjCBool = false
            guard FileManager.default.fileExists(atPath: inputs.root.path, isDirectory: &isDir), isDir.boolValue else {
                throw AgentError.inputUnreadable(inputs.root, underlying: CocoaError(.fileReadNoSuchFile))
            }
        }

        let sessionId = Session.ID(rawValue: request.sessionID ?? UUID())
        let session = Session(
            id: sessionId,
            worktree: request.worktree,
            mode: request.mode,
            kind: request.kind,
            addDirs: request.addDirs
        )

        return try await withBusySession(sessionId, attended: request.onQuestion != nil) {
            @Dependency(\.appConfigClient) var appConfigClient
            @Dependency(\.agentEnvironmentClient) var agentEnvironmentClient
            @Dependency(\.date.now) var now

            let config = appConfigClient.load()
            let profile = try config.agentProfile(for: request.kind.phase)
            let connection = try await connect(
                environment: await agentEnvironmentClient.environment(),
                sessionID: sessionId,
                kind: request.kind,
                mode: request.mode,
                worktree: request.worktree,
                workflowID: request.workflowID,
                database: request.database,
                profile: profile,
                inputs: request.inputs,
                addDirs: request.addDirs,
                choice: config.choice(for: request.kind.phase, startedWith: profile.id)
            ) { connection in
                do {
                    try recordSessionStart(
                        in: request.database,
                        sessionID: sessionId.rawValue,
                        workflowID: request.workflowID,
                        worktreePath: request.worktree.path,
                        mode: request.mode,
                        kind: request.kind,
                        issueNumber: request.issueNumber,
                        agentSessionID: connection.agentSessionID,
                        agentProfileID: profile.id,
                        at: now
                    )
                } catch {
                    await connection.close()
                    throw AgentError.storeWriteFailed(underlying: error)
                }
            }

            try await runTurn(
                on: connection,
                sessionID: sessionId,
                database: request.database,
                prompt: request.prompt,
                origin: request.origin,
                inputs: request.inputs,
                skill: request.skill,
                switchedOnTool: request.switchedOnTool,
                onQuestion: request.onQuestion
            )
            return session
        }
    }

    /// The extra directories a Session is opened with: the inputs' root, the caller's own, and the folder
    /// holding every bundled Skill, so the agent can read the files and scripts of whichever Skill a Turn
    /// switches to — a Session's directories are fixed once it opens. They're sent even to an agent that
    /// doesn't advertise taking them; one that ignores them reaches the folders by absolute path (ADR 0013).
    static func additionalDirectories(inputs: InputBundle?, addDirs: [URL]) -> [URL] {
        (inputs.map { [$0.root] } ?? []) + addDirs + [skillsFolder]
    }

    /// Starts a fresh agent process, with `environment` added to its own, for a Session that has none and
    /// reopens the agent's side of the Session on it. The process starts from the profile the Session
    /// recorded, whatever the Phase's choice in Settings has become since. The Session is put on the Phase's
    /// model, Effort and Fast mode as Settings has them now — but only while the Phase is still on that
    /// profile, since their values belong to one agent; otherwise the agent's defaults stand.
    private func reconnect(
        _ session: Session,
        environment: AgentEnvironment,
        database: any DatabaseWriter,
        inputs: InputBundle?
    ) async throws -> AgentConnection {
        @Dependency(\.appConfigClient) var appConfigClient

        let row = try await database.read { db in try SessionRow.find(session.id.rawValue).fetchOne(db) }
        guard let row, let agentSessionID = row.agentSessionID, let profileID = row.agentProfileID else {
            // No row, or one written before Sessions ran over ACP: there is no agent Session to reopen.
            throw AgentError.sessionNotConnected(id: session.id)
        }
        let config = appConfigClient.load()
        let profile = try config.agentProfile(recorded: profileID)
        let phase = session.kind.phase
        let choice = config.choice(for: phase, startedWith: profileID)
        let chosen = config.choice(for: phase)
        for option in PhaseConfigOption.allCases where option.value(in: choice) == nil {
            guard let skipped = option.value(in: chosen) else { continue }
            Self.logger.info(
                "Session \(session.id.rawValue.uuidString, privacy: .public) reopens on its agent's default \(option.name, privacy: .public): \(phase.rawValue, privacy: .public)'s \(option.name, privacy: .public) \(skipped, privacy: .public) is for another Agent profile than \(profile.name, privacy: .public), which the Session started with"
            )
        }
        return try await connect(
            environment: environment,
            sessionID: session.id,
            kind: session.kind,
            mode: session.mode,
            worktree: session.worktree,
            workflowID: row.workflowID,
            database: database,
            profile: profile,
            inputs: inputs,
            addDirs: session.addDirs,
            reopening: agentSessionID,
            choice: choice
        )
    }

    /// Starts an agent process for a Session on `profile`, with `environment` added to the profile's, opening
    /// the agent's side of the Session — or reopening `agentSessionID` when given — on `choice`'s model,
    /// Effort and Fast mode with the Session's directories and MCP servers, and registers it as the Session's
    /// connection once `beforeRegistering` has run on it. A failure saying the profile no longer works as
    /// saved, now or on a later Turn, disconnects it in the app config.
    private func connect(
        environment: AgentEnvironment,
        sessionID: Session.ID,
        kind: SessionKind,
        mode: AgentMode,
        worktree: URL,
        workflowID: UUID,
        database: any DatabaseWriter,
        profile: AgentProfile,
        inputs: InputBundle?,
        addDirs: [URL],
        reopening agentSessionID: SessionId? = nil,
        choice: PhaseAgentChoice = PhaseAgentChoice(),
        beforeRegistering: (AgentConnection) async throws -> Void = { _ in }
    ) async throws -> AgentConnection {
        @Dependency(\.harnessTeardownGrace) var teardownGrace

        // No server of an earlier process is left to answer what it announced.
        QuestionChannel(directory: QuestionChannel.directory(forSession: sessionID)).clear()
        let connection = try await AgentConnection.open(
            profile: profile,
            environment: environment,
            sessionID: sessionID,
            mode: mode,
            worktree: worktree,
            additionalDirectories: Self.additionalDirectories(inputs: inputs, addDirs: addDirs),
            mcpServers: Self.mcpServers(for: sessionID, kind: kind, workflowID: workflowID, database: database),
            reopening: agentSessionID,
            choice: choice,
            shutdownGrace: teardownGrace,
            disconnect: Self.disconnecting(profile)
        )
        try await beforeRegistering(connection)
        state.withLock { $0.connections[sessionID] = Connected(connection: connection, workflowID: workflowID) }
        return connection
    }

    /// Disconnects `profile` in the app config for a reason, provided it still starts the way it did when
    /// the Session's agent did: a profile edited since is already disconnected, and vouched for by nothing
    /// this agent did. The Session's own error is left as it is; Settings shows the profile disconnected.
    private static func disconnecting(_ profile: AgentProfile) -> @Sendable (DisconnectReason) -> Void {
        @Dependency(\.appConfigClient) var appConfigClient
        return { [appConfigClient] reason in
            var config = appConfigClient.load()
            guard let index = config.agentProfiles.firstIndex(where: { $0.id == profile.id }),
                  config.agentProfiles[index].launch == profile.launch
            else { return }
            config.agentProfiles[index].disconnect(reason)
            do {
                try appConfigClient.save(config)
                logger.info(
                    "Disconnected the Agent profile \(profile.name, privacy: .public): \(reason.title, privacy: .public)"
                )
            } catch {
                logger.error(
                    "Couldn't save the Agent profile \(profile.name, privacy: .public) as disconnected: \(error.localizedDescription, privacy: .public)"
                )
            }
        }
    }

    /// The MCP server every Session is opened with: Hercules's own tools, `ask_user` among them, served
    /// by the app binary re-executed against the Workflow database (ADR 0006). It is fixed once the
    /// Session is open, so a Turn switches a tool on in the Store rather than attaching it (ADR 0012).
    static func mcpServers(
        for sessionID: Session.ID, kind: SessionKind, workflowID: UUID, database: any DatabaseWriter
    ) -> [MCPServer] {
        [
            .herculesTools(
                command: HerculesMCP.serverCommand,
                databasePath: database.path,
                workflowID: workflowID,
                sessionID: sessionID.rawValue,
                kind: kind,
                channelDirectory: QuestionChannel.directory(forSession: sessionID)
            )
        ]
    }

    /// Runs one Turn on the Session's agent: inserts its `turn` row — which switches `switchedOnTool` on
    /// for this Turn alone, and `ask_user` too when there is an `onQuestion` to answer it (ADR 0012), and
    /// records the active `skill` and the prompt's `origin` — prompts the agent while its updates are projected into the Store live
    /// and its questions are put to `onQuestion`, and finalizes the row from how the Turn ended, which
    /// switches the tools off again — throwing when it didn't end cleanly.
    ///
    /// The prompt leads with the Session's preamble on its first Turn, and on a later one with a note
    /// when its tools or Skill changed since the last Turn the agent received (ADR 0013).
    private func runTurn(
        on connection: AgentConnection,
        sessionID: Session.ID,
        database: any DatabaseWriter,
        prompt: String,
        origin: TurnOrigin,
        inputs: InputBundle?,
        skill: SkillResource?,
        switchedOnTool: TurnTool?,
        onQuestion: QuestionHandler?
    ) async throws {
        @Dependency(\.date) var date
        @Dependency(\.uuid) var uuid
        @Dependency(\.continuousClock) var clock
        let startedAt = date.now
        let turnID = uuid()

        let previous: TurnRow?
        do {
            previous = try database.latestReceivedTurn(sessionID: sessionID.rawValue)
        } catch {
            throw AgentError.storeWriteFailed(underlying: error)
        }
        let preamble = try TurnPreamble.text(
            for: TurnSetup(switchedOn: switchedOnTool, askUser: onQuestion != nil, skill: skill?.fileUrl),
            after: previous.map { TurnSetup($0) }
        )

        do {
            try recordTurnStart(
                in: database,
                turnID: turnID,
                sessionID: sessionID.rawValue,
                userPrompt: prompt,
                origin: origin,
                switchedOn: switchedOnTool,
                askUserSwitchedOn: onQuestion != nil,
                skill: skill?.fileUrl,
                at: startedAt
            )
        } catch {
            throw AgentError.storeWriteFailed(underlying: error)
        }

        // The app's half of the Session's question channel, for this Turn's life. An unattended Turn
        // serves nothing: its row leaves `ask_user` off, so nothing is asked.
        let questions = onQuestion.map { onQuestion in
            Task { [channel = QuestionChannel(directory: QuestionChannel.directory(forSession: sessionID))] in
                try await channel.serve(onQuestion)
            }
        }
        defer { questions?.cancel() }

        let projection = TranscriptProjection(database: database, turnID: turnID)
        func finish(isError: Bool) {
            projection.finish(isError: isError, durationMs: Int(date.now.timeIntervalSince(startedAt) * 1000))
        }

        let stopReason: StopReason
        do {
            stopReason = try await connection.prompt(
                Self.promptContent(prompt, preamble: preamble, inputs: inputs),
                projection: projection,
                stopGrace: Self.stopGrace,
                clock: clock
            )
        } catch {
            finish(isError: true)
            switch error {
            case AgentError.cancelled, AgentError.agentExited, AgentError.malformedMessage:
                // The process is gone — killed, crashed or cut off; the Session's next Turn starts a
                // fresh one.
                _ = state.withLock { $0.connections.removeValue(forKey: sessionID) }
            default:
                break
            }
            throw error
        }

        switch stopReason {
        case .endTurn:
            finish(isError: false)
        case .cancelled:
            finish(isError: true)
            throw AgentError.cancelled
        case .unknown(AgentError.rateLimitStopReason):
            finish(isError: true)
            throw AgentError.rateLimited
        default:
            finish(isError: true)
            throw AgentError.turnStopped(stopReason: stopReason.rawValue)
        }
    }

    /// The Turn's prompt: the `preamble` Hercules leads it with, if any (ADR 0013), the user's text, then
    /// a link to each input file. The preamble is its own block, so the user's text stays exactly as
    /// typed. The links are absolute, so they resolve whatever the agent's working directory; their root
    /// is one of the Session's extra directories.
    static func promptContent(_ prompt: String, preamble: String? = nil, inputs: InputBundle?) -> [ContentBlock] {
        let lead = preamble.map { [ContentBlock.text(TextContent(text: $0))] } ?? []
        let text = ContentBlock.text(TextContent(text: prompt))
        let links = inputs.map { inputs in
            inputs.relativePaths.map { path in
                ContentBlock.resourceLink(
                    ResourceLink(name: path, uri: inputs.root.appending(path: path).absoluteString)
                )
            }
        } ?? []
        return lead + [text] + links
    }
}
