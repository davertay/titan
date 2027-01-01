import Foundation
import SQLiteData

/// A Hercules tool switched on for one Turn (ADR 0012). Every Session carries the tools server from
/// `session/new`, since ACP fixes a Session's MCP servers there; the Turn's own row says which of its
/// switched tools, if any, it may use. A call to a tool that is off is refused.
public enum TurnTool: Equatable, Sendable {
    /// Allocate's commit Turn: writes the Workflow's Issues.
    case createIssue
    /// The Design summary and PRD finalization Turns: writes the Phase's markdown Artifact to the URL
    /// the switch carries, so the model can't choose where it lands.
    case writeArtifact(URL)

    /// The tool's MCP name, as recorded in `turn.switchedOnTool`.
    public var name: String {
        switch self {
        case .createIssue: HerculesMCP.createIssueToolName
        case .writeArtifact: HerculesMCP.writeArtifactToolName
        }
    }

    /// Where a switched-on `write_artifact` writes; `nil` for any other tool.
    public var artifactURL: URL? {
        if case .writeArtifact(let url) = self { url } else { nil }
    }
}

extension TurnRow {
    /// The tool switched on for this Turn, or `nil` when none is.
    public var switchedOn: TurnTool? {
        switch switchedOnTool {
        case HerculesMCP.createIssueToolName:
            .createIssue
        case HerculesMCP.writeArtifactToolName:
            artifactPath.map { .writeArtifact(URL(fileURLWithPath: $0)) }
        default:
            nil
        }
    }
}

extension DatabaseReader {
    /// The tool switched on for the Session's running Turn, or `nil` when none is — or when no Turn is
    /// running, so a switch goes off with the Turn it was on for. Read fresh by the tools server on every
    /// call. One Turn runs per Session at a time; the latest wins over any a crash left unfinished.
    public func switchedOnTool(sessionID: UUID) throws -> TurnTool? {
        try runningTurn(sessionID: sessionID)?.switchedOn
    }

    /// Whether the Session's running Turn switches `ask_user` on — `false` when no Turn is running, so a
    /// question nobody will answer is refused rather than left blocking. Read fresh by the tools server
    /// on every call.
    public func isAskUserSwitchedOn(sessionID: UUID) throws -> Bool {
        try runningTurn(sessionID: sessionID)?.askUserSwitchedOn ?? false
    }

    /// The `SKILL.md` of the Skill active for the Session's running Turn, or `nil` when none is — or when
    /// no Turn is running. Read fresh by `load_skill` on every call (ADR 0013).
    public func activeSkill(sessionID: UUID) throws -> URL? {
        try runningTurn(sessionID: sessionID)?.skillPath.map { URL(fileURLWithPath: $0) }
    }

    /// The Session's latest unfinished Turn, the one its switches are read from.
    private func runningTurn(sessionID: UUID) throws -> TurnRow? {
        try read { db in
            try TurnRow
                .where { $0.sessionID.eq(sessionID) }
                .where { $0.durationMs.is(nil) }
                .where { !$0.isDeleted }
                .order { $0.createdAt.desc() }
                .fetchOne(db)
        }
    }
}
