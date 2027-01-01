import Agent
import Foundation
import MCP
import SQLiteData
import Store

// The stdio MCP server serving a Session's Hercules tools (ADR 0006): the app binary re-executed with
// `--mcp-server --db <workflow.sqlite> --workflow-id <uuid> --session-id <uuid> --question-channel <abs dir>`.
// The DB path, the ids and the channel are launch arguments fixed by the app and invisible to the model,
// so a call can't write to another Workflow or reach another Session's channel.
//
// The server is attached to every Session at `session/new`, and ACP fixes it there, so its tools are
// switched rather than attached per Turn (ADR 0012): `create_issue`, `write_artifact` and `ask_user` are
// refused unless the Session's running Turn switches them on, which each call reads fresh from the Store.
// Validate's `propose_issue` and `submit_review`, with `--validate`, are served to a Validate Session for
// its whole life, and `load_skill` to every Session (ADR 0013). It is the one Hercules server (ADR 0014).

let loadSkillTool = Tool(
    name: HerculesMCP.loadSkillToolName,
    description: """
        Read the Skill the host gave you for this part of the work: its full text, and the absolute path \
        of its folder, which holds the files and scripts the Skill refers to. Call it whenever you need \
        the Skill again — after your context is compacted, say.
        """,
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([:]),
    ])
)

let proposeIssueTool = Tool(
    name: HerculesMCP.proposeIssueToolName,
    description: """
        Propose a fix as a HITL Issue in the current Workflow, for a human to approve before it runs. \
        Supply only the title and body — the Workflow, the Issue number, and its proposed status are \
        fixed by the host.
        """,
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
            "title": .object([
                "type": .string("string"),
                "description": .string("A short title for the proposed fix."),
            ]),
            "body": .object([
                "type": .string("string"),
                "description": .string("The bulk one-shot spec for the fix."),
            ]),
        ]),
        "required": .array([.string("title"), .string("body")]),
    ])
)

let submitReviewTool = Tool(
    name: HerculesMCP.submitReviewToolName,
    description: """
        Hand back your review's Summary: the complete markdown report of what you found. Call it once \
        your review is done — a later call replaces an earlier one. Your final message is not read, so a \
        review that ends without this call fails. The Review it lands on is fixed by the host.
        """,
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
            "summary": .object([
                "type": .string("string"),
                "description": .string("The complete markdown review Summary."),
            ]),
        ]),
        "required": .array([.string("summary")]),
    ])
)

let writeArtifactTool = Tool(
    name: HerculesMCP.writeArtifactToolName,
    description: """
        Save the current Phase's document. Call once with the complete markdown; the destination file is \
        fixed by the host, so you supply only the content. Available only in a Turn the host switches \
        it on for.
        """,
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
            "markdown": .object([
                "type": .string("string"),
                "description": .string("The complete markdown document to save."),
            ]),
        ]),
        "required": .array([.string("markdown")]),
    ])
)

let createIssueTool = Tool(
    name: HerculesMCP.createIssueToolName,
    description: """
        Create one Allocate Issue in the current Workflow. Call once per Issue. The Issue's Workflow \
        is fixed by the host; you supply only the content. Available only in a Turn the host switches \
        it on for.
        """,
    inputSchema: .object([
        "type": .string("object"),
        "properties": .object([
            "number": .object([
                "type": .string("integer"),
                "description": .string("The per-Workflow 1…N number you assigned this Issue."),
            ]),
            "title": .object([
                "type": .string("string"),
                "description": .string("A short title for the Issue."),
            ]),
            "body": .object([
                "type": .string("string"),
                "description": .string("The bulk one-shot spec for the Issue."),
            ]),
            "dependencies": .object([
                "type": .string("array"),
                "items": .object(["type": .string("integer")]),
                "description": .string("The numbers of the other Issues this one depends on."),
            ]),
        ]),
        "required": .array([.string("number"), .string("title"), .string("body")]),
    ])
)

/// Serves the Session's Hercules tools: `load_skill`; `create_issue`, `write_artifact` and `ask_user`,
/// each switched on per Turn; and, with `validate`, Validate's `propose_issue` and `submit_review`. A
/// malformed call returns a tool error rather than tearing down the connection.
///
/// An `ask_user` call blocks for as long as the user takes to answer, and the server goes on serving the
/// connection meanwhile: the handler is an ordinary `async` closure the SDK dispatches off its receive
/// loop, so another call — a second question, or any other tool — is read and answered while the first
/// is still waiting.
public func makeHerculesMCPServer(
    workflowID: UUID,
    sessionID: UUID,
    database: any DatabaseWriter,
    channelDirectory: URL,
    validate: Bool = false
) async -> Server {
    let asker = QuestionAsker(channelDirectory: channelDirectory)
    let server = Server(
        name: HerculesMCP.serverName,
        version: "0.1.0",
        capabilities: .init(tools: .init(listChanged: false))
    )

    let tools = [loadSkillTool, createIssueTool, writeArtifactTool, askUserTool]
        + (validate ? [proposeIssueTool, submitReviewTool] : [])

    await server.withMethodHandler(ListTools.self) { _ in
        ListTools.Result(tools: tools)
    }

    await server.withMethodHandler(CallTool.self) { params in
        await herculesServerCall(
            params, workflowID: workflowID, sessionID: sessionID, database: database, asker: asker,
            validate: validate
        )
    }

    return server
}

/// What the model is told when it calls a tool its Turn hasn't switched on — as an error, and in words
/// that stop it retrying blindly: the tool is on only for the Turns that need it.
func toolNotAvailableText(_ name: String) -> String {
    """
    \(name) is not available this Turn: the host switches it on only for the Turns that need it. Do not \
    retry it; carry on without it.
    """
}

/// Serves one `tools/call` — the seam below the MCP transport, driven directly by tests. `ask_user` is
/// refused unless the Session's running Turn switches it on; otherwise the call blocks on the Session's
/// question channel until the user answers. Every other tool is served by ``issueServerCall``.
func herculesServerCall(
    _ params: CallTool.Parameters,
    workflowID: UUID,
    sessionID: UUID,
    database: any DatabaseWriter,
    asker: QuestionAsker,
    validate: Bool = false
) async -> CallTool.Result {
    guard params.name == askUserTool.name else {
        return issueServerCall(
            params, workflowID: workflowID, sessionID: sessionID, database: database, validate: validate
        )
    }
    func failure(_ text: String) -> CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: true)
    }
    do {
        guard try database.isAskUserSwitchedOn(sessionID: sessionID) else {
            return failure(toolNotAvailableText(params.name))
        }
    } catch {
        return failure("\(params.name) failed: \(error)")
    }
    return await askUserCall(params, asker: asker)
}

/// Serves one `tools/call` for every tool but `ask_user`, synchronously. A switched tool
/// is refused unless the Session's running Turn switches it on; `write_artifact` writes where the switch
/// says, never where the call does. `load_skill` reads the Skill the running Turn records, and
/// `submit_review` writes onto the Review the Session runs.
func issueServerCall(
    _ params: CallTool.Parameters,
    workflowID: UUID,
    sessionID: UUID,
    database: any DatabaseWriter,
    validate: Bool
) -> CallTool.Result {
    func text(_ text: String, isError: Bool = false) -> CallTool.Result {
        CallTool.Result(content: [.text(text: text, annotations: nil, _meta: nil)], isError: isError ? true : nil)
    }

    do {
        switch params.name {
        case loadSkillTool.name:
            guard let skill = try database.activeSkill(sessionID: sessionID) else {
                return text("No Skill is active this Turn.")
            }
            return text(try loadSkill(at: skill))
        case proposeIssueTool.name where validate:
            let row = try proposeIssue(
                ProposeIssueArguments(mcpArguments: params.arguments),
                workflowID: workflowID, into: database
            )
            return text(HerculesMCP.proposedIssueText(number: row.number))
        case submitReviewTool.name where validate:
            try submitReview(
                SubmitReviewArguments(mcpArguments: params.arguments),
                workflowID: workflowID, sessionID: sessionID, into: database
            )
            return text("Submitted your review Summary.")
        case createIssueTool.name:
            guard try database.switchedOnTool(sessionID: sessionID) == .createIssue else {
                return text(toolNotAvailableText(params.name), isError: true)
            }
            let row = try createIssue(
                CreateIssueArguments(mcpArguments: params.arguments),
                workflowID: workflowID, into: database
            )
            return text("Created Issue #\(row.number).")
        case writeArtifactTool.name:
            guard let url = try database.switchedOnTool(sessionID: sessionID)?.artifactURL else {
                return text(toolNotAvailableText(params.name), isError: true)
            }
            try writeArtifact(WriteArtifactArguments(mcpArguments: params.arguments), to: url.path)
            return text("Wrote artifact to \(url.path).")
        default:
            return text("Unknown tool \(params.name).", isError: true)
        }
    } catch {
        return text("\(params.name) failed: \(error)", isError: true)
    }
}

/// The `@main` re-exec branch, kept off the GUI path so the CLI invocation never initialises AppKit.
/// The flags parsed here are the `HerculesMCP` contract the descriptor in `Store` is built from.
public enum HerculesMCPLaunch {
    public struct Configuration: Equatable, Sendable {
        /// Path to the Workflow's `workflow.sqlite` file.
        public var databasePath: String
        public var workflowID: UUID
        /// The Session served, whose running Turn switches its tools on.
        public var sessionID: UUID
        /// Absolute path of the Session's question channel directory, which `ask_user` calls travel on.
        public var channelPath: String
        /// When `true`, serve Validate's `propose_issue` and `submit_review` as well.
        public var validate: Bool

        public init(
            databasePath: String, workflowID: UUID, sessionID: UUID, channelPath: String,
            validate: Bool = false
        ) {
            self.databasePath = databasePath
            self.workflowID = workflowID
            self.sessionID = sessionID
            self.channelPath = channelPath
            self.validate = validate
        }
    }

    /// Returns `nil` when the subcommand is absent (the GUI path) or its operands are missing/invalid.
    public static func parse(_ arguments: [String]) -> Configuration? {
        guard arguments.contains(HerculesMCP.serverSubcommand) else { return nil }
        guard
            let databasePath = mcpLaunchValue(of: HerculesMCP.databaseFlag, in: arguments),
            let workflowIDString = mcpLaunchValue(of: HerculesMCP.workflowIDFlag, in: arguments),
            let workflowID = UUID(uuidString: workflowIDString),
            let sessionIDString = mcpLaunchValue(of: HerculesMCP.sessionIDFlag, in: arguments),
            let sessionID = UUID(uuidString: sessionIDString),
            let channelPath = mcpLaunchValue(of: HerculesMCP.questionChannelFlag, in: arguments)
        else { return nil }
        return Configuration(
            databasePath: databasePath,
            workflowID: workflowID,
            sessionID: sessionID,
            channelPath: channelPath,
            validate: arguments.contains(HerculesMCP.validateFlag)
        )
    }

    /// Runs the stdio server until the client closes the connection.
    public static func run(_ configuration: Configuration) async throws {
        let directory = URL(fileURLWithPath: configuration.databasePath).deletingLastPathComponent()
        let database = try openWorkflowDatabase(at: directory)
        let server = await makeHerculesMCPServer(
            workflowID: configuration.workflowID,
            sessionID: configuration.sessionID,
            database: database,
            channelDirectory: URL(fileURLWithPath: configuration.channelPath, isDirectory: true),
            validate: configuration.validate
        )
        try await server.start(transport: StdioTransport())
        await server.waitUntilCompleted()
    }
}
