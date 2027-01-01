import ACP
import Foundation
import Store

public enum AgentError: Error, Sendable {
    /// No Agent profile is chosen for the Phase in Settings.
    case agentNotConfigured(phase: PhaseKind)
    /// The profile chosen for the Phase isn't connected as it is currently launched.
    case agentProfileDisconnected(name: String)
    /// Nothing named `command` exists, as a path or on `PATH`.
    case commandNotFound(command: String)
    /// The file at `path` exists but can't be run.
    case commandNotExecutable(path: String)
    /// The agent started but the `initialize` handshake failed.
    case handshakeFailed(reason: String, stderrTail: String)
    /// The agent completed the handshake but lacks capabilities a Session needs.
    case missingCapabilities([AgentCapability])
    /// The agent completed the handshake but didn't open the Session.
    case sessionNotCreated(reason: String, stderrTail: String)
    /// The agent opened the Session but doesn't offer the model chosen for its Phase.
    case modelUnavailable(model: String, profile: String)
    /// The agent opened the Session, offering the model chosen for its Phase, but didn't put the Session
    /// on it; `stderrTail` is the end of what it wrote to stderr.
    case modelRefused(model: String, reason: String, stderrTail: String)
    /// The agent opened the Session, and put it on its model, but doesn't offer the Effort chosen for its
    /// Phase.
    case effortUnavailable(effort: String, profile: String)
    /// The agent offers the Effort chosen for the Session's Phase but didn't set it; `stderrTail` is the
    /// end of what it wrote to stderr.
    case effortRefused(effort: String, reason: String, stderrTail: String)
    /// The agent opened the Session, and put it on its model and Effort, but doesn't offer the Fast mode
    /// chosen for its Phase.
    case fastModeUnavailable(fastMode: String, profile: String)
    /// The agent offers the Fast mode chosen for the Session's Phase but didn't set it; `stderrTail` is the
    /// end of what it wrote to stderr.
    case fastModeRefused(fastMode: String, reason: String, stderrTail: String)
    /// The agent completed the handshake but didn't reopen a Session it opened before.
    case sessionNotReopened(reason: String, stderrTail: String)
    /// The Agent profile a Session started with has been deleted, so its agent can't be started again.
    case agentProfileDeleted(id: AgentProfile.ID)
    /// The agent's process ended during a Turn.
    case agentExited(stderrTail: String)
    /// The agent wrote a line that isn't ACP, which ends the connection.
    case malformedMessage(line: String)
    /// The agent answered the Turn's prompt with an error.
    case turnFailed(message: String)
    /// The agent ended the Turn early for a reason of its own: a refusal, or a token or request limit.
    case turnStopped(stopReason: String)
    /// The agent ended the Turn with the `rate_limit` stop reason: the account hit one of its vendor's
    /// rate limits. ACP names no such stop reason, so only an agent reporting this exact extension value
    /// is recognised; prose that mentions a limit is not the agent saying it hit one.
    case rateLimited
    /// No agent process is running for the Session, and it has no agent Session recorded to reconnect to.
    case sessionNotConnected(id: Session.ID)
    /// Recording the Session or its Turn in the Workflow database failed.
    case storeWriteFailed(underlying: any Error)
    /// A file or folder Hercules hands the agent, such as a Skill's `SKILL.md`, can't be read.
    case inputUnreadable(URL, underlying: any Error)
    /// The Session is already running a Turn; it runs one at a time.
    case sessionBusy(id: Session.ID)
    /// The agent was stopped, while starting or during a Turn, before it finished.
    case cancelled
}

extension AgentError {
    /// The stop reason an agent ends a Turn with when it hit a rate limit.
    static let rateLimitStopReason = "rate_limit"
}

extension AgentError: LocalizedError {
    public var errorDescription: String? {
        switch self {
        case .agentNotConfigured(let phase):
            "No agent is configured for \(phase.rawValue.capitalized). Choose a connected Agent profile for it in Settings › Agents."
        case .agentProfileDisconnected(let name):
            "The Agent profile “\(name)” is disconnected. Connect it in Settings › Agents."
        case .commandNotFound(let command):
            "The agent command “\(command)” wasn't found, as a path or on PATH."
        case .commandNotExecutable(let path):
            "The agent command at \(path) can't be run: it isn't an executable file."
        case .handshakeFailed(let reason, let stderrTail):
            Self.withStderr("The agent's handshake failed: \(reason)", stderrTail)
        case .missingCapabilities(let capabilities):
            "The agent lacks capabilities a Session needs: \(capabilities.map(\.title).joined(separator: ", "))."
        case .sessionNotCreated(let reason, let stderrTail):
            Self.withStderr("The agent didn't open the Session: \(reason)", stderrTail)
        case .modelUnavailable(let model, let profile):
            "The Agent profile “\(profile)” doesn't offer the model “\(model)”. Update the profile's connection to refresh its models, or pick another in Settings."
        case .modelRefused(let model, let reason, let stderrTail):
            Self.withStderr("The agent didn't put the Session on the model “\(model)”: \(reason)", stderrTail)
        case .effortUnavailable(let effort, let profile):
            "The Agent profile “\(profile)” doesn't offer the Effort “\(effort)” on the Phase's model. Update the profile's connection to refresh its options, or pick another in Settings."
        case .effortRefused(let effort, let reason, let stderrTail):
            Self.withStderr("The agent didn't set the Session's Effort to “\(effort)”: \(reason)", stderrTail)
        case .fastModeUnavailable(let fastMode, let profile):
            "The Agent profile “\(profile)” doesn't offer the Fast mode “\(fastMode)” on the Phase's model. Update the profile's connection to refresh its options, or pick another in Settings."
        case .fastModeRefused(let fastMode, let reason, let stderrTail):
            Self.withStderr("The agent didn't set the Session's Fast mode to “\(fastMode)”: \(reason)", stderrTail)
        case .sessionNotReopened(let reason, let stderrTail):
            Self.withStderr("The agent didn't reopen the Session: \(reason)", stderrTail)
        case .agentProfileDeleted:
            "The Agent profile this Session started with has been deleted, so its agent can't be started again."
        case .agentExited(let stderrTail):
            Self.withStderr("The agent exited during the Turn.", stderrTail)
        case .malformedMessage(let line):
            Self.notACP(line)
        case .turnFailed(let message):
            "The agent failed the Turn: \(message)"
        case .turnStopped(let stopReason):
            "The agent stopped the Turn early (\(stopReason))."
        case .rateLimited:
            "The agent hit a rate limit."
        case .sessionNotConnected(let id):
            "No agent is running for Session \(id.rawValue.uuidString)."
        case .storeWriteFailed(underlying: let underlying):
            "Hercules couldn't record the Session in the Workflow database: \(underlying.localizedDescription)"
        case .inputUnreadable(let url, underlying: let underlying):
            "Hercules couldn't read \(url.path): \(underlying.localizedDescription)"
        case .sessionBusy(id: let id):
            "Session \(id.rawValue.uuidString) is already running a Turn."
        case .cancelled:
            "The agent was stopped before it finished."
        }
    }

    /// Words an agent writing `line`, which isn't ACP.
    static func notACP(_ line: String) -> String {
        "The agent wrote something that isn't ACP: \(line.prefix(200))"
    }

    private static func withStderr(_ message: String, _ stderrTail: String) -> String {
        let tail = stderrTail.trimmingCharacters(in: .whitespacesAndNewlines)
        return tail.isEmpty ? message : "\(message)\n\(tail)"
    }
}

/// A step in starting an agent's Session that fails when its request does.
enum ConnectionStep {
    /// The `initialize` handshake.
    case handshake
    /// `session/new`.
    case open
    /// `session/resume` or `session/load`.
    case reopen
    /// `session/set_config_option` for the Session's model.
    case setModel
    /// `session/set_config_option` for the Session's Effort.
    case setEffort
    /// `session/set_config_option` for the Session's Fast mode.
    case setFastMode
    /// `session/prompt`.
    case prompt

    /// Words why the agent failed this step with `error`.
    func reason(for error: any Error) -> String {
        switch error {
        case JSONRPCConnectionError.agentExited:
            "The agent exited before \(completing)."
        case JSONRPCConnectionError.malformedMessage(let line):
            AgentError.notACP(line)
        case let error as JSONRPCError:
            "The agent refused \(refusing): \(error.message)"
        case is DecodingError:
            "The agent's answer to \(request) isn't valid ACP."
        default:
            self == .handshake
                ? "The agent couldn't be started: \(error.localizedDescription)"
                : error.localizedDescription
        }
    }

    /// Why the agent failing this step with `error` disconnects its Agent profile, or `nil` when the
    /// failure says nothing lasting about the profile. Only two are definitive: refusing a saved model,
    /// Effort or Fast mode, and answering `session/new` or the prompt with `auth_required`. An agent that
    /// exits, writes something that isn't ACP, or fails any other way may well start next time.
    func disconnectReason(for error: any Error) -> DisconnectReason? {
        guard error is JSONRPCError else { return nil }
        switch self {
        case .open, .prompt: return error.isAuthRequired ? .notLoggedIn : nil
        case .setModel: return .refusedModel
        case .setEffort: return .refusedEffort
        case .setFastMode: return .refusedFastMode
        case .handshake, .reopen: return nil
        }
    }

    private var completing: String {
        switch self {
        case .handshake: "completing the handshake"
        case .open: "opening the Session"
        case .reopen: "reopening the Session"
        case .setModel: "setting the Session's model"
        case .setEffort: "setting the Session's Effort"
        case .setFastMode: "setting the Session's Fast mode"
        case .prompt: "answering the prompt"
        }
    }

    private var refusing: String {
        switch self {
        case .handshake: "the handshake"
        case .open: "to open the Session"
        case .reopen: "to reopen the Session"
        case .setModel: "to set the Session's model"
        case .setEffort: "to set the Session's Effort"
        case .setFastMode: "to set the Session's Fast mode"
        case .prompt: "the prompt"
        }
    }

    private var request: String {
        switch self {
        case .handshake: "the handshake"
        case .open: "its request to open the Session"
        case .reopen: "its request to reopen the Session"
        case .setModel: "its request to set the Session's model"
        case .setEffort: "its request to set the Session's Effort"
        case .setFastMode: "its request to set the Session's Fast mode"
        case .prompt: "the prompt"
        }
    }
}
