import Foundation

public struct Session: Codable, Sendable, Hashable, Identifiable {
    public let id: ID
    public let worktree: URL
    public let mode: AgentMode
    /// The surface this Session serves; scopes its Turns to one Chat (ADR 0005).
    public let kind: SessionKind
    /// Extra directories the agent can read, passed in `session/new` alongside any `InputBundle`'s root,
    /// even to an agent that doesn't advertise taking them (ADR 0013).
    public let addDirs: [URL]

    public init(
        id: ID,
        worktree: URL,
        mode: AgentMode,
        kind: SessionKind,
        addDirs: [URL] = []
    ) {
        self.id = id
        self.worktree = worktree
        self.mode = mode
        self.kind = kind
        self.addDirs = addDirs
    }

    public struct ID: Codable, Sendable, Hashable, RawRepresentable {
        public let rawValue: UUID

        public init(rawValue: UUID) {
            self.rawValue = rawValue
        }
    }
}
