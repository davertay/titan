import ACP
import Store
import Testing

@testable import Agent

@Suite("PermissionPolicy")
struct PermissionPolicyTests {
    @Test(arguments: [ToolKind.read, .edit, .delete, .move, .search, .execute, .think, .fetch, .switchMode, .other])
    func aWriteSessionIsAllowedEverything(kind: ToolKind) {
        #expect(PermissionPolicy.verdict(for: ToolCallUpdate(toolCallId: "call", kind: kind), mode: .write) == .allow)
    }

    @Test func aReadOnlySessionIsRefusedWhatWritesAndAllowedTheRest() {
        let verdicts = [ToolKind.read, .edit, .delete, .move, .search, .think, .fetch, .switchMode, .other].map { kind in
            PermissionPolicy.verdict(for: ToolCallUpdate(toolCallId: "call", kind: kind), mode: .readOnly)
        }
        #expect(verdicts == [.allow, .refuse, .refuse, .refuse, .allow, .allow, .allow, .refuse, .allow])
        // Hercules's own MCP tools may come without a kind.
        #expect(PermissionPolicy.verdict(for: ToolCallUpdate(toolCallId: "call"), mode: .readOnly) == .allow)
    }

    @Test(arguments: [
        "gh issue view 3",
        "  gh pr list --state open",
        #"gh issue list --search "is:open (label:bug OR label:crash)""#,
        "gh api 'repos/{owner}/{repo}/issues?per_page=5'",
        #"gh issue view 3 --jq '.body | length' --json body"#,
    ])
    func aReadOnlySessionMayRunGh(command: String) {
        #expect(verdict(readOnlyRunning: .string(command)) == .allow)
    }

    @Test(arguments: [
        "rm -rf build",
        "ghx issue view 3",
        "/tmp/gh issue view 3",
        "GH_TOKEN=x gh issue view 3",
        "gh issue view 3 && rm -rf .",
        "gh issue view 3; rm -rf .",
        "gh issue view 3 | sh",
        "gh issue view 3 > notes.md",
        "gh issue view $(rm -rf .)",
        #"gh issue view "$(rm -rf .)""#,
        "gh issue view `rm -rf .`",
        "gh issue view 3\nrm -rf .",
        "gh issue view 3 &",
        "gh issue view 'unclosed",
        "",
    ])
    func aReadOnlySessionMayNotRunAnythingElse(command: String) {
        #expect(verdict(readOnlyRunning: .string(command)) == .refuse)
    }

    @Test func anArgumentVectorIsCheckedAsRunWithoutAShell() {
        #expect(verdict(readOnlyRunning: ["gh", "issue", "view", "3"]) == .allow)
        #expect(verdict(readOnlyRunning: ["gh", "issue", "view", "3; rm -rf ."]) == .allow)
        #expect(verdict(readOnlyRunning: ["rm", "-rf", "build"]) == .refuse)
        #expect(verdict(readOnlyRunning: []) == .refuse)
    }

    @Test func aShellInAnArgumentVectorHasItsCommandLineChecked() {
        #expect(verdict(readOnlyRunning: ["/bin/bash", "-lc", "gh issue view 3"]) == .allow)
        #expect(verdict(readOnlyRunning: ["zsh", "-c", "gh issue view 3 && rm -rf ."]) == .refuse)
        #expect(verdict(readOnlyRunning: ["bash", "-lc", "rm -rf build"]) == .refuse)
    }

    @Test func aCommandTheAgentDoesntSpellOutIsRefused() {
        let untold = ToolCallUpdate(toolCallId: "call", kind: .execute, title: "gh issue view 3")
        #expect(PermissionPolicy.verdict(for: untold, mode: .readOnly) == .refuse)
        #expect(verdict(readOnlyRunning: 3) == .refuse)
    }

    @Test func aCommandGivenOnlyAsABacktickedTitleIsCheckedLikeACommandLine() {
        #expect(verdict(readOnlyTitled: "`gh issue view 112 --json title,body,comments,labels`") == .allow)
        #expect(verdict(readOnlyTitled: "`gh issue view 3 && rm -rf .`") == .refuse)
        #expect(verdict(readOnlyTitled: "`rm -rf build`") == .refuse)
        // Cursor escapes each backtick in the command, so a substitution still reads as one.
        #expect(verdict(readOnlyTitled: #"`gh issue view \`rm -rf .\``"#) == .refuse)
        #expect(verdict(readOnlyTitled: "`gh issue view` then `rm -rf .`") == .refuse)
        #expect(verdict(readOnlyTitled: "``") == .refuse)
        #expect(verdict(readOnlyTitled: "`") == .refuse)
    }

    @Test func aBacktickedTitleIsUnescapedIntoTheCommand() {
        let toolCall = ToolCallUpdate(toolCallId: "call", kind: .execute, title: #"`gh issue view \`3\``"#)
        #expect(ToolCallCommand(toolCall: toolCall) == .shell("gh issue view `3`"))
    }

    @Test func theRawInputWinsOverTheTitle() {
        let toolCall = ToolCallUpdate(
            toolCallId: "call", kind: .execute, title: "`gh issue view 3`", rawInput: ["command": "rm -rf build"]
        )
        #expect(PermissionPolicy.verdict(for: toolCall, mode: .readOnly) == .refuse)
    }

    private func verdict(readOnlyTitled title: String) -> PermissionPolicy.Verdict {
        PermissionPolicy.verdict(for: ToolCallUpdate(toolCallId: "call", kind: .execute, title: title), mode: .readOnly)
    }

    private func verdict(readOnlyRunning command: JSONValue) -> PermissionPolicy.Verdict {
        let toolCall = ToolCallUpdate(toolCallId: "call", kind: .execute, rawInput: ["command": command])
        return PermissionPolicy.verdict(for: toolCall, mode: .readOnly)
    }
}
