/// Who authored a Turn's prompt, as persisted in `turn.origin` and `turn.hostLabel`. A host Turn's prompt
/// is a long instruction nobody typed, so the Chat shows its label in place of it.
public enum TurnOrigin: Equatable, Sendable {
    /// Typed in the composer.
    case user
    /// Sent by Hercules from a button, under the short display name the Chat shows for it.
    case host(label: String)

    /// The `turn.origin` string of a user Turn.
    public static let userRawValue = "user"
    /// The `turn.origin` string of a host Turn.
    public static let hostRawValue = "host"

    /// The `turn.origin` string.
    public var rawValue: String {
        switch self {
        case .user: Self.userRawValue
        case .host: Self.hostRawValue
        }
    }

    /// The `turn.hostLabel`; `nil` for a user Turn.
    public var hostLabel: String? {
        if case .host(let label) = self { label } else { nil }
    }
}

extension TurnRow {
    /// The persisted origin parsed into the vocabulary. Anything but `host` reads as a user Turn, as
    /// every Turn recorded before the column did.
    public var originValue: TurnOrigin {
        origin == TurnOrigin.hostRawValue ?.host(label: hostLabel ?? "") : .user
    }
}
