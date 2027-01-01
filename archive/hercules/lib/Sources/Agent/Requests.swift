import Foundation
import Skills
import SQLiteData
import Store

public struct StartRequest: Sendable {
    public let prompt: String
    /// Who authored `prompt`, recorded on the Turn's row so the Chat can tell a host Turn from a typed one.
    public let origin: TurnOrigin
    public let worktree: URL
    public let mode: AgentMode
    public let inputs: InputBundle?
    /// The Turn's rows are projected into this live as the agent streams (ADR 0003).
    public let database: any DatabaseWriter
    public let workflowID: UUID
    public let kind: SessionKind
    /// Pre-generated so the caller can forward-link the Session before the run starts (Validate writes
    /// `review.sessionID` up front so its card's activity updates live); `nil` mints a fresh id.
    public let sessionID: UUID?
    /// Set only for `execute`-kind runs, so the Issue's transcript is recoverable; `nil` for chat.
    public let issueNumber: Int?
    /// The Skill active for this Turn, or `nil` for none (ADR 0013). The first Turn's prompt carries it,
    /// `load_skill` hands it back, and its folder sits in the skills folder, one of the Session's extra
    /// directories.
    public let skill: SkillResource?
    /// Extra directories the agent can read, passed in `session/new` alongside any `InputBundle`'s root
    /// and the Skill's folder — see `AgentConnection.open`.
    public let addDirs: [URL]
    /// The Hercules tool switched on for this Turn only (ADR 0012); `nil` switches none on.
    public let switchedOnTool: TurnTool?
    /// Answers the questions this Turn's agent puts to the user, blocking the call that asked until it
    /// returns (``QuestionHandler``). Supplying one is how a caller says a human is watching, and switches
    /// `ask_user` on for this Turn (ADR 0012); `nil` means nobody is, and a call is refused.
    public let onQuestion: QuestionHandler?

    public init(
        prompt: String,
        origin: TurnOrigin = .user,
        worktree: URL,
        mode: AgentMode,
        inputs: InputBundle? = nil,
        database: any DatabaseWriter,
        workflowID: UUID,
        kind: SessionKind,
        sessionID: UUID? = nil,
        issueNumber: Int? = nil,
        skill: SkillResource? = nil,
        addDirs: [URL] = [],
        switchedOnTool: TurnTool? = nil,
        onQuestion: QuestionHandler? = nil
    ) {
        self.prompt = prompt
        self.origin = origin
        self.worktree = worktree
        self.mode = mode
        self.inputs = inputs
        self.database = database
        self.workflowID = workflowID
        self.kind = kind
        self.sessionID = sessionID
        self.issueNumber = issueNumber
        self.skill = skill
        self.addDirs = addDirs
        self.switchedOnTool = switchedOnTool
        self.onQuestion = onQuestion
    }
}

public struct SendRequest: Sendable {
    public let prompt: String
    /// Who authored `prompt`, recorded on the Turn's row so the Chat can tell a host Turn from a typed one.
    public let origin: TurnOrigin
    public let session: Session
    public let inputs: InputBundle?
    public let database: any DatabaseWriter
    /// The Skill active for this Turn, or `nil` for none (ADR 0013). Per Turn, not pinned on the Session:
    /// a Session can change Skill between Turns, as when Allocate resumes the Design Session under
    /// to-issues or to-prd. A change reaches the agent as a note on the Turn's prompt.
    public let skill: SkillResource?
    /// The Hercules tool switched on for this Turn only (ADR 0012); `nil` switches none on. An ACP
    /// agent takes a Session's MCP servers once, at `session/new`, so a Turn switches a tool on rather
    /// than attaching it.
    public let switchedOnTool: TurnTool?
    /// Answers the questions this Turn's agent puts to the user (``QuestionHandler``), switching
    /// `ask_user` on for this Turn; `nil` leaves it off (ADR 0012). Per Turn, not pinned on the Session:
    /// whether a human is watching is a fact about the Turn.
    public let onQuestion: QuestionHandler?

    public init(
        prompt: String,
        origin: TurnOrigin = .user,
        session: Session,
        inputs: InputBundle? = nil,
        database: any DatabaseWriter,
        skill: SkillResource? = nil,
        switchedOnTool: TurnTool? = nil,
        onQuestion: QuestionHandler? = nil
    ) {
        self.prompt = prompt
        self.origin = origin
        self.session = session
        self.inputs = inputs
        self.database = database
        self.skill = skill
        self.switchedOnTool = switchedOnTool
        self.onQuestion = onQuestion
    }
}

public struct InputBundle: Sendable {
    public let root: URL
    public let relativePaths: [String]

    public init(root: URL, relativePaths: [String]) {
        self.root = root
        self.relativePaths = relativePaths
    }
}
