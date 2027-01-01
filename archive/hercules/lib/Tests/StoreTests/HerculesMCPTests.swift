import Testing

import Store

/// The result texts `IssueMCP` builds and `Chat` reads back, defined once in `HerculesMCP`.
@Suite("HerculesMCP result texts")
struct HerculesMCPTests {
    @Test("propose_issue's number reads back from the text it is built into", arguments: [1, 12, 4_096])
    func proposedIssueRoundTrips(number: Int) {
        let text = HerculesMCP.proposedIssueText(number: number)
        #expect(HerculesMCP.proposedIssueNumber(in: text) == number)
        #expect(HerculesMCP.proposedIssueNumber(in: "```\n\(text)\n```") == number)
    }

    @Test("Text that isn't propose_issue's result has no number", arguments: [
        "", "Created Issue #3.", "Proposed Issue #.", "propose_issue failed: locked",
    ])
    func noProposedNumber(output: String) {
        #expect(HerculesMCP.proposedIssueNumber(in: output) == nil)
    }

    @Test("ask_user's cancelled prefix names the tool")
    func askUserCancelledPrefix() {
        #expect(HerculesMCP.askUserCancelledPrefix == "ask_user cancelled:")
    }
}
