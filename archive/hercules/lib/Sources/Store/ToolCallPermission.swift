/// How Hercules answered an agent's permission request for a tool call (ADR 0011), as persisted in
/// `tool_call.permission`.
public enum ToolCallPermission: String, Codable, Sendable, CaseIterable {
    case allowed
    case refused
}

extension ToolCallRow {
    /// The persisted verdict parsed into the vocabulary; `nil` when the agent never asked, or for an
    /// unrecognised stored string.
    public var permissionValue: ToolCallPermission? { permission.flatMap(ToolCallPermission.init(rawValue:)) }
}
