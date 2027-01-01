/// What a `message_run` row is a run of, re-read by every transcript consumer (chat bubbles, activity
/// tallies). One home for the raw strings so the writer and the switches over them can't drift.
public enum MessageRunKind: String, Codable, Sendable, CaseIterable {
    /// Agent message chunks: the assistant's reply.
    case message
    /// Agent thought chunks: its reasoning.
    case thought
}

extension MessageRunRow {
    /// The persisted kind parsed into the vocabulary, or `nil` for an unrecognised stored string.
    public var kindValue: MessageRunKind? { MessageRunKind(rawValue: kind) }
}
