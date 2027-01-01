import Foundation
import SQLiteData
import StructuredQueries

// Per-Workflow SQLite schema. Each row carries the sync-ready conventions from ADR 0003 (UUID PK,
// timestamps, `isDeleted`); CloudKit sync is not enabled yet, the schema is merely shaped for it.

@Table("workflow")
public struct WorkflowRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var repoPath: String
    /// The user-editable title. Empty means unnamed; the UI falls back to the bare repo name.
    public var title: String
    /// The part of the Workflow's branch name after `<branchPrefix>/`. Empty means no slug.
    public var slug: String
    /// The prefix of the Workflow's branch names, taken from the config when the Workflow was created and
    /// kept, so changing the setting later doesn't lose track of an existing Workflow's branch.
    public var branchPrefix: String
    /// The pull request Validate opened for the Workflow's branch, once it has. Both are set together.
    public var pullRequestNumber: Int?
    public var pullRequestURL: String?
    /// The commit `origin`'s copy of the Workflow's branch pointed at after Validate last pushed it, so
    /// whether there's anything new to push is decided locally.
    public var pushedCommit: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        repoPath: String = "",
        title: String = "",
        slug: String = "",
        branchPrefix: String = defaultBranchPrefix,
        pullRequestNumber: Int? = nil,
        pullRequestURL: String? = nil,
        pushedCommit: String? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.repoPath = repoPath
        self.title = title
        self.slug = slug
        self.branchPrefix = branchPrefix
        self.pullRequestNumber = pullRequestNumber
        self.pullRequestURL = pullRequestURL
        self.pushedCommit = pushedCommit
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

@Table("phase")
public struct PhaseRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var workflowID: UUID
    public var kind: String
    public var status: String
    public var artifactPath: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        workflowID: UUID,
        kind: String,
        status: String,
        artifactPath: String? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.workflowID = workflowID
        self.kind = kind
        self.status = status
        self.artifactPath = artifactPath
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

@Table("session")
public struct SessionRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var workflowID: UUID
    public var worktreePath: String
    public var mode: String
    /// The surface this Session serves; one Session per (workflowID, kind) (ADR 0005).
    public var kind: String
    /// Set only on `execute`-kind Sessions, linking the run back to its Issue; `nil` for chat surfaces.
    public var issueNumber: Int?
    /// The agent's own id for this Session, as its `session/new` returned it. `nil` only on rows
    /// written before Sessions ran over ACP.
    public var agentSessionID: String?
    /// The Agent profile the Session started with. Its later Turns run on this profile whatever the
    /// Phase's choice in Settings has become since.
    public var agentProfileID: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        workflowID: UUID,
        worktreePath: String,
        mode: String,
        kind: String,
        issueNumber: Int? = nil,
        agentSessionID: String? = nil,
        agentProfileID: UUID? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.workflowID = workflowID
        self.worktreePath = worktreePath
        self.mode = mode
        self.kind = kind
        self.issueNumber = issueNumber
        self.agentSessionID = agentSessionID
        self.agentProfileID = agentProfileID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

@Table("turn")
public struct TurnRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var sessionID: UUID
    public var userPrompt: String
    public var finalAnswer: String?
    public var isError: Bool
    public var durationMs: Int?
    /// Tokens in the agent's context, from the Turn's last `usage_update`; `nil` if it sent none.
    public var contextTokens: Int?
    /// The agent's context window in tokens, from the same `usage_update`.
    public var contextWindow: Int?
    /// The Session's cumulative cost as of the Turn's last `usage_update` — ACP reports cost for the
    /// whole Session, not per Turn. `nil` when the agent reports no cost.
    public var costAmount: Double?
    /// The ISO 4217 currency of `costAmount`.
    public var costCurrency: String?
    /// The name of the Hercules tool switched on for this Turn only, or `nil` when none is (ADR 0012).
    /// Read through ``switchedOn``.
    public var switchedOnTool: String?
    /// Where a switched-on `write_artifact` writes — carried by the switch, never by the tool's call.
    public var artifactPath: String?
    /// Whether `ask_user` is switched on for this Turn — whether a human is watching it to answer
    /// (ADR 0012). Its own switch rather than a ``switchedOnTool``, since an attended Turn may switch a
    /// writer on too.
    public var askUserSwitchedOn: Bool
    /// The `SKILL.md` of the Skill active for this Turn, or `nil` when none is (ADR 0013). `load_skill`
    /// reads it, and the next Turn compares against it to say whether the Skill changed.
    public var skillPath: String?
    /// Who authored ``userPrompt``: `user` for the composer, `host` for a prompt Hercules sent from a
    /// button. Read with ``hostLabel`` through ``originValue``.
    public var origin: String
    /// The short display name a host Turn shows in place of its prompt; `nil` for a user Turn.
    public var hostLabel: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        sessionID: UUID,
        userPrompt: String = "",
        finalAnswer: String? = nil,
        isError: Bool = false,
        durationMs: Int? = nil,
        contextTokens: Int? = nil,
        contextWindow: Int? = nil,
        costAmount: Double? = nil,
        costCurrency: String? = nil,
        switchedOnTool: String? = nil,
        artifactPath: String? = nil,
        askUserSwitchedOn: Bool = false,
        skillPath: String? = nil,
        origin: String = TurnOrigin.user.rawValue,
        hostLabel: String? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.sessionID = sessionID
        self.userPrompt = userPrompt
        self.finalAnswer = finalAnswer
        self.isError = isError
        self.durationMs = durationMs
        self.contextTokens = contextTokens
        self.contextWindow = contextWindow
        self.costAmount = costAmount
        self.costCurrency = costCurrency
        self.switchedOnTool = switchedOnTool
        self.artifactPath = artifactPath
        self.askUserSwitchedOn = askUserSwitchedOn
        self.skillPath = skillPath
        self.origin = origin
        self.hostLabel = hostLabel
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

@Table("issue")
public struct IssueRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var workflowID: UUID
    /// Per-Workflow 1…N number assigned by the agent during Allocate; `dependencies` reference these.
    public var number: Int
    public var title: String
    /// The bulk one-shot spec for the Issue.
    public var body: String
    /// The `number`s of the other Issues this one depends on, stored as a JSON array in a TEXT column.
    @Column(as: [Int].JSONRepresentation.self)
    public var dependencies: [Int]
    public var status: String
    /// Why the last Execute run of this Issue failed; `nil` unless `status` is `failed`. Captured even
    /// when the agent throws before any `turn` row exists (e.g. the agent's command can't be found).
    public var failureReason: String?
    /// The worktree HEAD this Issue's work must move off, captured when its **first** Execute attempt
    /// starts and held across every re-run — an attempt interrupted after committing leaves work the
    /// next attempt must still be credited for. `nil` before the first attempt and once `done`.
    public var baselineSHA: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        workflowID: UUID,
        number: Int,
        title: String = "",
        body: String = "",
        dependencies: [Int] = [],
        status: String = Status.new.rawValue,
        failureReason: String? = nil,
        baselineSHA: String? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.workflowID = workflowID
        self.number = number
        self.title = title
        self.body = body
        self.dependencies = dependencies
        self.status = status
        self.failureReason = failureReason
        self.baselineSHA = baselineSHA
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

@Table("review")
public struct ReviewRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var workflowID: UUID
    /// The review Persona this row belongs to (`ReviewPersona` rawValue); one row per (workflowID, kind),
    /// upserted on each run — no run history.
    public var kind: String
    public var status: String
    /// The Persona's captured Summary; set on `reviewed`, `nil` otherwise.
    public var summary: String?
    /// Why the last run of this Persona failed; `nil` unless `status` is `failed`.
    public var failureReason: String?
    /// Forward link to the run's Session, for a future transcript viewer; `nil` until the run records one.
    public var sessionID: UUID?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        workflowID: UUID,
        kind: String,
        status: String,
        summary: String? = nil,
        failureReason: String? = nil,
        sessionID: UUID? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.workflowID = workflowID
        self.kind = kind
        self.status = status
        self.summary = summary
        self.failureReason = failureReason
        self.sessionID = sessionID
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

/// A run of consecutive agent message chunks, or of consecutive thought chunks, within a Turn — one row
/// however many chunks the agent streamed it in (ADR 0002).
@Table("message_run")
public struct MessageRunRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var turnID: UUID
    /// The row's place in its Turn, numbered together with the Turn's `tool_call` rows.
    public var position: Int
    /// A `MessageRunKind` rawValue.
    public var kind: String
    public var text: String
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        turnID: UUID,
        position: Int,
        kind: String,
        text: String = "",
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.turnID = turnID
        self.position = position
        self.kind = kind
        self.text = text
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

/// One ACP tool call, updated in place as its `tool_call_update`s arrive, so each call is one row
/// however often its status, content or locations change (ADR 0002). The JSON columns hold the ACP
/// values as the agent sent them.
@Table("tool_call")
public struct ToolCallRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var turnID: UUID
    /// The row's place in its Turn, numbered together with the Turn's `message_run` rows.
    public var position: Int
    /// The agent's id for the call, unique within its Session.
    public var toolCallID: String
    public var title: String
    /// The ACP tool kind (`read`, `edit`, `execute`, …); `nil` when the agent gave none.
    public var kind: String?
    /// The ACP status: `pending`, `in_progress`, `completed` or `failed`.
    public var status: String
    /// A JSON array of ACP tool-call content.
    public var content: String
    /// A JSON array of ACP tool-call locations.
    public var locations: String
    /// The tool's input as JSON; `nil` when the agent sent none.
    public var rawInput: String?
    /// The tool's output as JSON; `nil` when the agent sent none.
    public var rawOutput: String?
    /// How Hercules answered the agent's permission request for the call: a ``ToolCallPermission``
    /// rawValue, read through ``permissionValue``. `nil` when the agent never asked.
    public var permission: String?
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        turnID: UUID,
        position: Int,
        toolCallID: String,
        title: String = "",
        kind: String? = nil,
        status: String = "pending",
        content: String = "[]",
        locations: String = "[]",
        rawInput: String? = nil,
        rawOutput: String? = nil,
        permission: String? = nil,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.turnID = turnID
        self.position = position
        self.toolCallID = toolCallID
        self.title = title
        self.kind = kind
        self.status = status
        self.content = content
        self.locations = locations
        self.rawInput = rawInput
        self.rawOutput = rawOutput
        self.permission = permission
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

/// A Turn's latest plan. ACP sends the whole plan on every update, so each replaces the last and a
/// Turn has at most one row.
@Table("plan")
public struct PlanRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var turnID: UUID
    /// A JSON array of ACP plan entries.
    public var entries: String
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        turnID: UUID,
        entries: String = "[]",
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.turnID = turnID
        self.entries = entries
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}

/// The original JSON of one `session/update` the Transcript projected, kept for debugging beside the
/// row it was projected into.
@Table("session_update")
public struct SessionUpdateRow: Identifiable, Equatable, Sendable {
    public let id: UUID
    public var turnID: UUID
    /// Arrival order within the Turn.
    public var sequence: Int
    /// The row the update was projected into: a `message_run`, `tool_call` or `plan` row, or for a
    /// `usage_update` the `turn` itself.
    public var targetID: UUID
    /// The notification's `update` object.
    public var json: String
    public var createdAt: Date
    public var updatedAt: Date
    public var isDeleted: Bool

    public init(
        id: UUID,
        turnID: UUID,
        sequence: Int,
        targetID: UUID,
        json: String,
        createdAt: Date,
        updatedAt: Date,
        isDeleted: Bool = false
    ) {
        self.id = id
        self.turnID = turnID
        self.sequence = sequence
        self.targetID = targetID
        self.json = json
        self.createdAt = createdAt
        self.updatedAt = updatedAt
        self.isDeleted = isDeleted
    }
}
