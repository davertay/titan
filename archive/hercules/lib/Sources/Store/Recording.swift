import Foundation
import SQLiteData

/// Inserts the `session` row for a Session's first Turn, once the agent has opened its side of it.
public func recordSessionStart(
    in database: any DatabaseWriter,
    sessionID: UUID,
    workflowID: UUID,
    worktreePath: String,
    mode: AgentMode,
    kind: SessionKind,
    issueNumber: Int? = nil,
    agentSessionID: String,
    agentProfileID: UUID,
    at now: Date
) throws {
    try database.write { db in
        try SessionRow.insert {
            SessionRow(
                id: sessionID,
                workflowID: workflowID,
                worktreePath: worktreePath,
                mode: mode.rawValue,
                kind: kind.rawValue,
                issueNumber: issueNumber,
                agentSessionID: agentSessionID,
                agentProfileID: agentProfileID,
                createdAt: now,
                updatedAt: now
            )
        }
        .execute(db)
    }
}

/// Inserts the `turn` row, carrying the tool `switchedOn` for this Turn and whether it switches
/// `ask_user` on (ADR 0012), the `SKILL.md` of the Skill active for it (ADR 0013), and who authored its
/// prompt; the Agent finalizes this same row when the Turn ends.
public func recordTurnStart(
    in database: any DatabaseWriter,
    turnID: UUID,
    sessionID: UUID,
    userPrompt: String,
    origin: TurnOrigin = .user,
    switchedOn tool: TurnTool? = nil,
    askUserSwitchedOn: Bool = false,
    skill: URL? = nil,
    at now: Date
) throws {
    try database.write { db in
        try TurnRow.insert {
            TurnRow(
                id: turnID,
                sessionID: sessionID,
                userPrompt: userPrompt,
                switchedOnTool: tool?.name,
                artifactPath: tool?.artifactURL?.path,
                askUserSwitchedOn: askUserSwitchedOn,
                skillPath: skill?.path,
                origin: origin.rawValue,
                hostLabel: origin.hostLabel,
                createdAt: now,
                updatedAt: now
            )
        }
        .execute(db)
    }
}
