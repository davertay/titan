import ACP
import Foundation

/// The command an `execute` tool call asks to run, read from its raw input. ``PermissionPolicy`` judges
/// it, and the Chat shows it to the user, so both read the same command.
public enum ToolCallCommand: Equatable, Sendable, CustomStringConvertible {
    /// A command line a shell runs.
    case shell(String)
    /// An argument vector run as is, without a shell.
    case arguments([String])

    /// Agents put the command in a `command` member: a shell command line (Claude, OpenCode), or an
    /// argument vector (Codex), which may itself be a shell running a command line. `nil` when there is
    /// none to read.
    public init?(rawInput: JSONValue?) {
        switch rawInput?["command"] {
        case .string(let line):
            self = .shell(line)
        case .array(let values):
            let arguments = values.compactMap { value -> String? in
                if case .string(let argument) = value { argument } else { nil }
            }
            guard arguments.count == values.count, !arguments.isEmpty else { return nil }
            if arguments.count == 3,
               ["sh", "bash", "zsh"].contains((arguments[0] as NSString).lastPathComponent),
               ["-c", "-lc"].contains(arguments[1]) {
                self = .shell(arguments[2])
            } else {
                self = .arguments(arguments)
            }
        default:
            return nil
        }
    }

    /// The command `toolCall` asks to run: from its raw input, or else from its title. Cursor's agent
    /// leaves the command out of a permission request's raw input and gives it only as the title, in
    /// backticks, with each backtick inside escaped by a backslash. `nil` when neither spells it out.
    public init?(toolCall: ToolCallUpdate) {
        if let command = ToolCallCommand(rawInput: toolCall.rawInput) {
            self = command
            return
        }
        guard let title = toolCall.title, title.count >= 2, title.hasPrefix("`"), title.hasSuffix("`") else {
            return nil
        }
        let escaped = String(title.dropFirst().dropLast())
        guard !escaped.replacing("\\`", with: "").contains("`") else { return nil }
        self = .shell(escaped.replacing("\\`", with: "`"))
    }

    public var description: String {
        switch self {
        case .shell(let line): line
        case .arguments(let arguments): arguments.joined(separator: " ")
        }
    }
}
