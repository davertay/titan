import Foundation

/// A custom MCP server for a Session, passed to the agent in `session/new` for it to start.
public struct MCPServer: Codable, Sendable, Hashable {
    public let name: String
    public let command: String
    public let args: [String]
    public let env: [String: String]

    public init(
        name: String,
        command: String,
        args: [String] = [],
        env: [String: String] = [:]
    ) {
        self.name = name
        self.command = command
        self.args = args
        self.env = env
    }
}

/// The re-exec wire contract for the app's stdio MCP servers (ADR 0006): the launch flags the app
/// binary is re-executed with, the server name, and the tool names. The one home shared by the render
/// side (the descriptors the Agent attaches, via the factories below) and the parse side (`IssueMCP`'s
/// launch parsers), so renaming a flag can't drift the two apart.
public enum HerculesMCP {
    /// The MCP server name: one server serves every Hercules tool (ADR 0014).
    public static let serverName = "hercules"

    /// The command every one of these servers is launched as: the app binary re-executed. It branches
    /// into the stdio server at `@main` before AppKit boots, so no separate helper binary is embedded
    /// (ADR 0006). Here rather than at each descriptor's call site because the descriptors are
    /// completed inside the Agent, where the Session's id is known.
    public static var serverCommand: String {
        Bundle.main.executableURL?.path ?? CommandLine.arguments[0]
    }

    /// The `@main` re-exec subcommand serving the Session's Hercules tools: `load_skill` (ADR 0013),
    /// `create_issue`, `write_artifact` and `ask_user`, each switched on per Turn (ADR 0012), and
    /// Validate's `propose_issue` and `submit_review`.
    public static let serverSubcommand = "--mcp-server"
    /// Adds Validate's `propose_issue` (host-numbered, `proposed`) and `submit_review` (the Persona's
    /// Summary) to the server's tools.
    public static let validateFlag = "--validate"
    /// Operand flag: path to the Workflow's `workflow.sqlite`.
    public static let databaseFlag = "--db"
    /// Operand flag: the Workflow's id, so a call can't write to another Workflow.
    public static let workflowIDFlag = "--workflow-id"
    /// Operand flag: the Session's id, whose running Turn says which tools are switched on (ADR 0012).
    public static let sessionIDFlag = "--session-id"
    /// Operand flag: the absolute directory a blocking `ask_user` call announces itself in and its
    /// answer comes back through. The Session's own, so an answer can't be read as another Session's.
    public static let questionChannelFlag = "--question-channel"

    public static let createIssueToolName = "create_issue"
    public static let proposeIssueToolName = "propose_issue"
    public static let submitReviewToolName = "submit_review"
    public static let writeArtifactToolName = "write_artifact"
    public static let askUserToolName = "ask_user"
    public static let loadSkillToolName = "load_skill"

    // The result texts the chat reads a call back from, built by `IssueMCP` and parsed by `Chat`.

    /// `propose_issue`'s result: `Proposed Issue #N.`, N being the host-assigned number.
    public static func proposedIssueText(number: Int) -> String {
        "Proposed Issue #\(number)."
    }

    /// The number in `propose_issue`'s result, the inverse of ``proposedIssueText(number:)``. Matched
    /// anywhere in the output, since the agent's adapter may have fenced it as code.
    public static func proposedIssueNumber(in output: String) -> Int? {
        guard let match = output.firstMatch(of: /Proposed Issue #(\d+)\./) else { return nil }
        return Int(match.1)
    }

    /// How `ask_user`'s result starts when the user dismisses the question.
    public static let askUserCancelledPrefix = "\(askUserToolName) cancelled:"
}

extension MCPServer {
    /// The Hercules tools server, attached to every Session at `session/new` — ACP fixes a Session's
    /// MCP servers there, so the tools can't be attached per Turn (ADR 0012). It serves `load_skill`
    /// (ADR 0013); `create_issue`, `write_artifact` and the blocking `ask_user`, each refused unless the
    /// Session's running Turn switches it on; and, for a Validate Session, `propose_issue` and
    /// `submit_review` for its whole life.
    ///
    /// The Store path, the Workflow and Session ids and the Session's question channel ride the launch
    /// arguments, invisible to the model (ADR 0006), so a call reads only its own Session's switches and
    /// can only reach its own Session's channel.
    public static func herculesTools(
        command: String, databasePath: String, workflowID: UUID, sessionID: UUID, kind: SessionKind,
        channelDirectory: URL
    ) -> MCPServer {
        var args = [HerculesMCP.serverSubcommand]
        if kind == .validate { args.append(HerculesMCP.validateFlag) }
        args += [
            HerculesMCP.databaseFlag, databasePath,
            HerculesMCP.workflowIDFlag, workflowID.uuidString,
            HerculesMCP.sessionIDFlag, sessionID.uuidString,
            HerculesMCP.questionChannelFlag, channelDirectory.path,
        ]
        return MCPServer(name: HerculesMCP.serverName, command: command, args: args)
    }
}
