import ACP
import Store

/// The fixed policy Hercules answers an agent's permission requests by, from the Session's AgentMode
/// and the tool call alone (ADR 0011). A `write` Session is allowed what it asks for. A `readOnly`
/// Session is refused edits, deletes, moves and mode switches, allowed to run only the commands in
/// ``allowedCommands``, and allowed everything else — reads, searches, fetches, and the tools Hercules
/// gives it over MCP.
enum PermissionPolicy {
    enum Verdict: Equatable, Sendable {
        case allow
        case refuse
    }

    /// The programs a `readOnly` Session may run, so Design and the Personas can still look up GitHub
    /// context.
    static let allowedCommands: Set<String> = ["gh"]

    static func verdict(for toolCall: ToolCallUpdate, mode: AgentMode) -> Verdict {
        switch mode {
        case .write:
            return .allow
        case .readOnly:
            switch toolCall.kind {
            case .edit, .delete, .move, .switchMode:
                return .refuse
            case .execute:
                return ToolCallCommand(toolCall: toolCall).map(isAllowed) == true ? .allow : .refuse
            default:
                return .allow
            }
        }
    }

    /// Whether `command` runs an allowed program and nothing else. A command line qualifies only when
    /// its first word is an allowed program and it chains, pipes, redirects and substitutes nothing, so
    /// `gh issue view 3 && rm -rf .` is refused.
    static func isAllowed(_ command: ToolCallCommand) -> Bool {
        switch command {
        case .arguments(let arguments):
            return arguments.first.map(allowedCommands.contains) ?? false
        case .shell(let line):
            guard runsOneProgram(line) else { return false }
            let program = line.drop { $0.isWhitespace }.prefix { !$0.isWhitespace }
            return allowedCommands.contains(String(program))
        }
    }

    /// Whether the shell would run `line` as a single simple command: outside quotes it has no `;`, `&`,
    /// `|`, `<`, `>`, parentheses or line breaks, and outside single quotes no `$` or backtick. Quotes
    /// must be closed.
    private static func runsOneProgram(_ line: String) -> Bool {
        var quote: Character?
        var escaped = false
        for character in line {
            if escaped {
                escaped = false
                continue
            }
            switch (quote, character) {
            case ("'"?, "'"):
                quote = nil
            case ("'"?, _):
                continue
            case (_, "\\"):
                escaped = true
            case (_, "$"), (_, "`"):
                return false
            case ("\""?, "\""):
                quote = nil
            case ("\""?, _):
                continue
            case (nil, "'"), (nil, "\""):
                quote = character
            case (nil, _) where ";&|<>()".contains(character) || character.isNewline:
                return false
            default:
                continue
            }
        }
        return quote == nil && !escaped
    }
}
