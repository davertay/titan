import Foundation
import Store
import Testing

@testable import Chat

/// What a tool call's one-line view reads: its text, its kind's icon and its permission badge.
@MainActor
@Suite("Tool call line")
struct ToolCallLineTests {
    static let now = Date()
    static let turnID = UUID()

    static func call(
        kind: String?, title: String = "Run a command", rawInput: String? = nil, permission: ToolCallPermission? = nil
    ) -> TranscriptToolCall {
        let row = ToolCallRow(
            id: UUID(), turnID: turnID, position: 0, toolCallID: "call-0", title: title, kind: kind,
            rawInput: rawInput, permission: permission?.rawValue, createdAt: now, updatedAt: now
        )
        return TranscriptToolCall(row: row, output: "")
    }

    @Test("An allowed call's line ends in a green check")
    func allowedBadge() throws {
        let badge = try #require(ToolCallLine(call: Self.call(kind: "read", permission: .allowed)).permissionBadge)
        #expect(badge.symbolName == "checkmark")
        #expect(badge.label == nil)
        #expect(badge.tint == .green)
        #expect(badge.help == "Permission allowed")
    }

    @Test("A refused call's line ends in a red slashed circle and the word Denied")
    func refusedBadge() throws {
        let badge = try #require(ToolCallLine(call: Self.call(kind: "execute", permission: .refused)).permissionBadge)
        #expect(badge.symbolName == "nosign")
        #expect(badge.label == "Denied")
        #expect(badge.tint == .red)
        #expect(badge.help == "Permission denied")
    }

    @Test("A call the agent never asked about has no badge")
    func neverAskedHasNoBadge() {
        #expect(ToolCallLine(call: Self.call(kind: "read")).permissionBadge == nil)
    }

    @Test("An execute call reads as its shell command line")
    func executeShellLine() {
        let call = Self.call(kind: "execute", rawInput: #"{"command":"git status --short"}"#)
        #expect(call.lineText == "git status --short")
    }

    @Test("An execute call reads as its argument vector, joined")
    func executeArgumentVector() {
        let call = Self.call(kind: "execute", rawInput: #"{"command":["swift","test","--filter","Chat"]}"#)
        #expect(call.lineText == "swift test --filter Chat")
    }

    @Test("An execute call whose argument vector runs a shell reads as the shell's command line")
    func executeShellInArgumentVector() {
        let call = Self.call(kind: "execute", rawInput: #"{"command":["/bin/zsh","-lc","ls -la"]}"#)
        #expect(call.lineText == "ls -la")
    }

    @Test("An execute call with no readable command falls back to its title")
    func executeFallsBackToTitle() {
        #expect(Self.call(kind: "execute", title: "Bash").lineText == "Bash")
        #expect(Self.call(kind: "execute", title: "Bash", rawInput: #"{"cmd":"ls"}"#).lineText == "Bash")
        #expect(Self.call(kind: "execute", title: "Bash", rawInput: "not json").lineText == "Bash")
    }

    @Test("Any other kind reads as its title, even with a command in its input")
    func otherKindsReadAsTitle() {
        let read = Self.call(kind: "read", title: "Read README.md", rawInput: #"{"command":"cat README.md"}"#)
        #expect(read.lineText == "Read README.md")
        #expect(Self.call(kind: nil, title: "mcp__hercules__ask_user").lineText == "mcp__hercules__ask_user")
    }

    @Test("Each kind has its own icon, and anything else a wrench")
    func kindIcons() {
        let symbols = ["read", "edit", "execute", "search", "fetch", "think", "other"].map {
            ToolCallLine.symbolName(for: Self.call(kind: $0).kind)
        }
        #expect(symbols == [
            "doc.text", "pencil", "terminal", "magnifyingglass", "globe", "wrench.and.screwdriver",
            "wrench.and.screwdriver",
        ])
        #expect(ToolCallLine.symbolName(for: nil) == "wrench.and.screwdriver")
    }

    @Test("A multi-line command folds onto one line")
    func singleLine() {
        #expect(ToolCallLine.singleLine("cd lib\nswift build") == "cd lib swift build")
    }
}
