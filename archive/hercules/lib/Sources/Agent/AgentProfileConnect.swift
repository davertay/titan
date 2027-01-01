import ACP
import Dependencies
import DependenciesMacros
import Foundation

/// An ACP capability Hercules can't run a Session without. Extra directories (`additionalDirectories`)
/// aren't one: an agent that doesn't advertise them is sent them anyway, and one that ignores them
/// reaches the Session's directories by absolute path (ADR 0013).
public enum AgentCapability: String, CaseIterable, Equatable, Sendable {
    /// `session/resume` or `session/load`, so a Session can be reopened after its process ends.
    case sessionResumeOrLoad

    public var title: String {
        switch self {
        case .sessionResumeOrLoad: "session resume or load"
        }
    }

    /// The required capabilities `capabilities` lacks, in declaration order.
    public static func missing(from capabilities: AgentCapabilities?) -> [AgentCapability] {
        allCases.filter { capability in
            switch capability {
            case .sessionResumeOrLoad:
                capabilities?.sessionCapabilities?.resume == nil && capabilities?.loadSession != true
            }
        }
    }
}

/// What connecting an Agent profile found.
public enum AgentProfileConnectResult: Equatable, Sendable {
    /// The agent completed the handshake, has every required capability and opened a Session, which
    /// offered `models`: empty when the agent has no `model` option. `modelOptions` holds the Effort and
    /// Fast mode options the agent offered on its default model and on each of `models`.
    case passed(models: ConfigChoices, modelOptions: PerModelOptions = .empty)
    /// The agent completed the handshake but lacks these capabilities.
    case missingCapabilities([AgentCapability])
    /// Nothing named `command` exists, as a path or on `PATH`.
    case commandNotFound(command: String)
    /// The file at `path` exists but can't be run.
    case commandNotExecutable(path: String)
    /// The agent started but the `initialize` handshake failed; `stderrTail` is the end of what it
    /// wrote to stderr.
    case handshakeFailed(reason: String, stderrTail: String)
    /// The agent completed the handshake but didn't open a Session; `stderrTail` is the end of what it
    /// wrote to stderr.
    case sessionNotCreated(reason: String, stderrTail: String)
    /// The agent opened a Session but didn't answer the prompt: it refused it, exited first, or took too
    /// long. `stderrTail` is the end of what it wrote to stderr.
    case promptFailed(reason: String, stderrTail: String)
    /// The agent answered `session/new` or the prompt with ACP's `auth_required` error: it isn't logged in.
    /// Hercules doesn't log it in; its own CLI does.
    case notLoggedIn

    public var isPassed: Bool {
        if case .passed = self { true } else { false }
    }
}

/// Checks that an Agent profile starts an agent Hercules can work with: resolves its command, runs the
/// ACP `initialize` handshake, checks the agent's capabilities, and opens a Session with `session/new` to
/// learn which models the agent offers. It then puts the Session on each model in turn with
/// `session/set_config_option`, to learn the Effort and Fast mode options the agent offers there.
/// Finally it puts the Session back on the agent's default model and sends one tiny prompt, which costs
/// a handful of tokens, so an agent that isn't logged in fails the connect.
public enum AgentProfileConnect {
    /// What connecting asks the agent.
    static let prompt = "Reply with the single word OK"

    /// Connects the profile. An agent that doesn't answer `initialize`, or the prompt, within `timeout` fails.
    /// Any stop reason passes.
    ///
    /// The agent runs in, and opens its Session on, a new directory in `temporaryDirectory`, deleted
    /// afterwards. The agent may keep its own history entry for that Session.
    public static func run(
        _ launch: AgentLaunch,
        timeout: Duration = AgentHandshake.defaultTimeout,
        temporaryDirectory: URL = FileManager.default.temporaryDirectory
    ) async -> AgentProfileConnectResult {
        let outcome = await withSession(
            launch, timeout: timeout, temporaryDirectory: temporaryDirectory
        ) { connection, session throws(PromptFailed) in
            let modelOption = session.configOptions?.modelOption
            let modelOptions = await probe(modelOption, of: session, on: connection)
            try await sendPrompt(on: session, backOn: modelOption, over: connection, timeout: timeout)
            return (modelOption?.choices ?? .empty, modelOptions)
        }
        switch outcome {
        case .finished(let (models, modelOptions)): return .passed(models: models, modelOptions: modelOptions)
        case .profileFailed(let result): return result
        case .failed(.refused(let error), _) where error.isAuthRequired: return .notLoggedIn
        case .failed(let failure, let stderrTail): return .promptFailed(reason: failure.reason, stderrTail: stderrTail)
        }
    }

    /// The Effort and Fast mode options `session` offers on the agent's default model, and on each of
    /// `modelOption`'s models once the Session is put on it. A model the agent won't put the Session on
    /// has none: it doesn't fail the connect, since only a Phase's run shows whether a model works.
    private static func probe(
        _ modelOption: SelectConfigOption?,
        of session: NewSessionResponse,
        on connection: JSONRPCConnection
    ) async -> PerModelOptions {
        var options = PerModelOptions(agentDefault: ModelOptions(session.configOptions ?? []))
        for model in modelOption?.choices.choices ?? [] {
            let configOptions = try? await AgentConnection.set(
                .model, to: model.value, of: session.sessionId, offered: session.configOptions ?? [], on: connection
            )
            options.models[model.value] = ModelOptions(configOptions ?? [])
        }
        return options
    }

    /// Puts `session` back on `modelOption`'s current model, which ``probe(_:of:on:)`` moved it off, and
    /// sends the connect's prompt, which the agent must answer within `timeout`. A model the agent won't put
    /// the Session back on doesn't fail the connect: the prompt still shows whether the agent is logged in.
    private static func sendPrompt(
        on session: NewSessionResponse,
        backOn modelOption: SelectConfigOption?,
        over connection: JSONRPCConnection,
        timeout: Duration
    ) async throws(PromptFailed) {
        if let modelOption, !modelOption.choices.choices.isEmpty, let model = modelOption.choices.defaultValue {
            _ = try? await AgentConnection.set(
                .model, to: model, of: session.sessionId, offered: session.configOptions ?? [], on: connection
            )
        }
        let request = PromptRequest(sessionId: session.sessionId, prompt: [.text(TextContent(text: prompt))])
        do {
            _ = try await within(timeout) {
                try await connection.request(ACPMethod.Agent.sessionPrompt, params: request, as: PromptResponse.self)
            }
        } catch is TimedOut {
            throw .timedOut(timeout)
        } catch {
            throw .refused(error)
        }
    }

    /// The agent didn't answer the connect's prompt.
    private enum PromptFailed: Error {
        /// It failed the prompt with this error.
        case refused(any Error)
        /// It didn't answer within this limit.
        case timedOut(Duration)

        var reason: String {
            switch self {
            case .refused(let error):
                ConnectionStep.prompt.reason(for: error)
            case .timedOut(let limit):
                "The agent didn't answer the prompt within \(limit.formatted(.units(allowed: [.seconds])))."
            }
        }
    }

    /// Starts `launch`'s agent in a new directory in `temporaryDirectory`, deleted afterwards; runs the
    /// handshake and capability check; opens a Session on the directory with `session/new`; and runs
    /// `body` on the connection and the Session before shutting the agent down. An agent that doesn't
    /// answer `initialize` within `timeout` fails the handshake.
    fileprivate static func withSession<Value: Sendable, Failure: Error>(
        _ launch: AgentLaunch,
        timeout: Duration,
        temporaryDirectory: URL,
        _ body: (JSONRPCConnection, NewSessionResponse) async throws(Failure) -> Value
    ) async -> SessionConnectOutcome<Value, Failure> {
        @Dependency(\.agentEnvironmentClient) var agentEnvironmentClient
        let directory = temporaryDirectory.appending(path: "hercules-connect-\(UUID().uuidString)")
        let process: AgentProcess
        switch launch.process(adding: await agentEnvironmentClient.environment(), workingDirectory: directory) {
        case .success(let resolved): process = resolved
        case .failure(let unlaunchable): return .profileFailed(unlaunchable.connectResult)
        }
        defer { try? FileManager.default.removeItem(at: directory) }

        let stderr = StderrTail(limit: 4096)
        let outcome: Result<Value, any Error>
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            outcome = .success(try await process.withConnection(stderr: stderr) { connection in
                let response = try await AgentHandshake.initialize(connection, timeout: timeout)
                let missing = AgentCapability.missing(from: response.agentCapabilities)
                guard missing.isEmpty else { throw SessionConnectStepFailure<Failure>.missingCapabilities(missing) }
                let session: NewSessionResponse
                do {
                    session = try await connection.request(
                        ACPMethod.Agent.sessionNew,
                        params: NewSessionRequest(cwd: directory.path, mcpServers: []),
                        as: NewSessionResponse.self
                    )
                } catch {
                    throw SessionConnectStepFailure<Failure>.sessionNotCreated(error)
                }
                do throws(Failure) {
                    return try await body(connection, session)
                } catch {
                    throw SessionConnectStepFailure.bodyFailed(error)
                }
            })
        } catch {
            outcome = .failure(error)
        }

        let stderrTail = stderr.text.trimmingCharacters(in: .whitespacesAndNewlines)
        switch outcome {
        case .success(let value):
            return .finished(value)
        case .failure(let failure as SessionConnectStepFailure<Failure>):
            switch failure {
            case .missingCapabilities(let missing):
                return .profileFailed(.missingCapabilities(missing))
            case .sessionNotCreated(let error) where error.isAuthRequired:
                return .profileFailed(.notLoggedIn)
            case .sessionNotCreated(let error):
                return .profileFailed(.sessionNotCreated(reason: ConnectionStep.open.reason(for: error), stderrTail: stderrTail))
            case .bodyFailed(let error):
                return .failed(error, stderrTail: stderrTail)
            }
        case .failure(let error):
            return .profileFailed(.handshakeFailed(
                reason: AgentHandshake.reason(for: error, timeout: timeout), stderrTail: stderrTail
            ))
        }
    }
}

/// How ``AgentProfileConnect/withSession(_:timeout:temporaryDirectory:_:)`` ended.
private enum SessionConnectOutcome<Value, Failure: Error> {
    /// The body returned `value`.
    case finished(Value)
    /// The agent didn't start, failed the handshake or capability check, or didn't open the Session,
    /// as connecting the profile reports it.
    case profileFailed(AgentProfileConnectResult)
    /// The body failed with `error`; `stderrTail` is the end of what the agent wrote to stderr.
    case failed(Failure, stderrTail: String)
}

/// A step of ``AgentProfileConnect/withSession(_:timeout:temporaryDirectory:_:)`` after the handshake failed.
private enum SessionConnectStepFailure<Failure: Error>: Error {
    case missingCapabilities([AgentCapability])
    /// `session/new` failed with this error.
    case sessionNotCreated(any Error)
    /// The body failed with this error.
    case bodyFailed(Failure)
}

extension Error {
    /// Whether this is ACP's `auth_required` error, which an agent that isn't logged in answers with.
    var isAuthRequired: Bool {
        (self as? JSONRPCError)?.code == .authenticationRequired
    }
}

/// An operation run ``within(_:_:)`` didn't finish in time.
struct TimedOut: Error {}

/// Runs `operation`, throwing ``TimedOut`` once `limit` has passed and cancelling it.
func within<T: Sendable>(
    _ limit: Duration,
    _ operation: @escaping @Sendable () async throws -> T
) async throws -> T {
    try await withThrowingTaskGroup(of: T?.self) { group in
        group.addTask { try await operation() }
        group.addTask {
            try await Task.sleep(for: limit)
            return nil
        }
        defer { group.cancelAll() }
        guard let result = try await group.next() ?? nil else { throw TimedOut() }
        return result
    }
}

/// The ACP `initialize` handshake, as both connecting a profile and a Session's start perform it.
@usableFromInline
enum AgentHandshake {
    /// How long both wait for the agent to answer `initialize`, so a connect passes on what a Session starts.
    @usableFromInline
    static let defaultTimeout: Duration = .seconds(60)

    /// The `initialize` request Hercules sends: no file system or terminal services, since agents use
    /// their own tools in the worktree.
    static let initializeRequest = InitializeRequest(
        protocolVersion: ACPSchema.protocolVersion,
        clientCapabilities: ClientCapabilities(),
        clientInfo: Implementation(name: "hercules", title: "Hercules", version: "1")
    )

    private struct WrongVersion: Error {
        var version: ProtocolVersion
    }

    /// Sends `initialize` and returns the agent's answer, provided it speaks Hercules's protocol version.
    /// Throws when the agent doesn't answer within `timeout`; ``reason(for:timeout:)`` words any failure.
    static func initialize(_ connection: JSONRPCConnection, timeout: Duration) async throws -> InitializeResponse {
        let response = try await within(timeout) {
            try await connection.request(ACPMethod.Agent.initialize, params: initializeRequest, as: InitializeResponse.self)
        }
        guard response.protocolVersion == ACPSchema.protocolVersion else {
            throw WrongVersion(version: response.protocolVersion)
        }
        return response
    }

    static func reason(for error: any Error, timeout: Duration) -> String {
        switch error {
        case is TimedOut:
            return "The agent didn't answer the handshake within \(timeout.formatted(.units(allowed: [.seconds])))."
        case let error as WrongVersion:
            return "The agent speaks ACP version \(error.version); Hercules speaks version \(ACPSchema.protocolVersion)."
        default:
            return ConnectionStep.handshake.reason(for: error)
        }
    }
}

extension AgentLaunch {
    /// Why a launch can't start a process.
    enum Unlaunchable: Error, Equatable {
        case notFound(command: String)
        case notExecutable(path: String)

        /// What connecting a profile reports for this.
        var connectResult: AgentProfileConnectResult {
            switch self {
            case .notFound(let command): .commandNotFound(command: command)
            case .notExecutable(let path): .commandNotExecutable(path: path)
            }
        }

        /// What starting a Session throws for this.
        var agentError: AgentError {
            switch self {
            case .notFound(let command): .commandNotFound(command: command)
            case .notExecutable(let path): .commandNotExecutable(path: path)
            }
        }
    }

    /// The agent process this launch starts, with its command resolved and its environment set on top
    /// of the app's: `added`'s variables, then the profile's, which win. The profile's own `PATH` wins
    /// too; otherwise the app's is widened with `added`'s directories and the usual Homebrew ones, which
    /// an app launched from the Dock doesn't inherit.
    func process(
        adding added: AgentEnvironment = AgentEnvironment(),
        inheritedPath: String? = ProcessInfo.processInfo.environment["PATH"],
        workingDirectory: URL? = nil,
        shutdownGrace: Duration = .seconds(2)
    ) -> Result<AgentProcess, Unlaunchable> {
        let path = environment["PATH"] ?? AgentCommand.augmentedPath(
            inherited: inheritedPath, additions: added.pathDirectories + AgentCommand.pathAdditions
        )
        let executable: URL
        switch AgentCommand.resolve(command, searchPath: path) {
        case .found(let url): executable = url
        case .notFound: return .failure(.notFound(command: command))
        case .notExecutable(let url): return .failure(.notExecutable(path: url.path))
        }
        var environment = added.variables.merging(environment) { $1 }
        environment["PATH"] = path
        return .success(AgentProcess(
            executable: executable,
            arguments: arguments,
            environment: environment,
            workingDirectory: workingDirectory,
            shutdownGrace: shutdownGrace
        ))
    }
}

/// Finds the program a command names: an Agent profile's, or any other CLI Hercules runs (`gh`).
public enum AgentCommand {
    /// Directories added to an inherited `PATH`. A macOS app launched from Finder or the Dock inherits
    /// launchd's minimal `PATH` (`/usr/bin:/bin:/usr/sbin:/sbin`), which omits Homebrew, where agents
    /// and the CLIs they call (`gh`, `node`) are usually installed.
    public static let pathAdditions = ["/opt/homebrew/bin", "/opt/homebrew/sbin", "/usr/local/bin"]

    /// Prepends `additions` to the inherited `PATH`, dropping any already present so their existing
    /// position is preserved, and any repeated.
    public static func augmentedPath(inherited: String?, additions: [String] = pathAdditions) -> String {
        let existing = (inherited ?? "/usr/bin:/bin:/usr/sbin:/sbin")
            .split(separator: ":", omittingEmptySubsequences: true).map(String.init)
        var seen = Set(existing)
        let prefix = additions.filter { seen.insert($0).inserted }
        return (prefix + existing).joined(separator: ":")
    }

    public enum Resolution: Equatable, Sendable {
        case found(URL)
        case notFound
        case notExecutable(URL)
    }

    /// A command containing `/` is a path, with `~` expanded; a bare name is looked up in each
    /// directory of `searchPath`, and the first executable match wins. `inspect` says what is at a
    /// path, so tests can stand in for the file system.
    public static func resolve(
        _ command: String,
        searchPath: String,
        inspect: (URL) -> Resolution = AgentCommand.inspect
    ) -> Resolution {
        let command = command.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !command.isEmpty else { return .notFound }
        if command.contains("/") {
            return inspect(URL(fileURLWithPath: (command as NSString).expandingTildeInPath))
        }
        var nonExecutable: URL?
        for directory in searchPath.split(separator: ":") {
            let candidate = URL(fileURLWithPath: String(directory)).appending(path: command)
            switch inspect(candidate) {
            case .found(let url): return .found(url)
            case .notExecutable(let url): nonExecutable = nonExecutable ?? url
            case .notFound: continue
            }
        }
        return nonExecutable.map(Resolution.notExecutable) ?? .notFound
    }

    /// What is at `url` on the real file system: an executable file, something else, or nothing.
    public static func inspect(_ url: URL) -> Resolution {
        var isDirectory: ObjCBool = false
        guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory) else { return .notFound }
        guard !isDirectory.boolValue, FileManager.default.isExecutableFile(atPath: url.path) else {
            return .notExecutable(url)
        }
        return .found(url)
    }
}

/// Connects Agent profiles. Settings goes through this so its tests can stub the outcome.
@DependencyClient
public struct AgentProfileConnector: Sendable {
    public var run: @Sendable (_ launch: AgentLaunch) async -> AgentProfileConnectResult = { _ in
        .handshakeFailed(reason: "unimplemented", stderrTail: "")
    }
}

extension AgentProfileConnector: DependencyKey {
    public static let liveValue = AgentProfileConnector(
        run: { await AgentProfileConnect.run($0) }
    )

    /// Launches nothing: waits a moment, so a preview shows the spinner, then connects with a few models.
    public static let previewValue = AgentProfileConnector(
        run: { _ in
            try? await Task.sleep(for: .seconds(1))
            return .passed(models: ConfigChoices(
                choices: [
                    .init(value: "opus", name: "Opus"),
                    .init(value: "sonnet", name: "Sonnet"),
                    .init(value: "haiku", name: "Haiku"),
                ],
                defaultValue: "opus"
            ))
        }
    )
}

extension DependencyValues {
    public var agentProfileConnector: AgentProfileConnector {
        get { self[AgentProfileConnector.self] }
        set { self[AgentProfileConnector.self] = newValue }
    }
}
