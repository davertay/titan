import Testing

@testable import Store

@Suite("MarkdownOutline")
struct MarkdownOutlineTests {
    @Test func theTitleIsTheFirstHashHeading() {
        #expect(MarkdownOutline("Intro.\n\n## Aside\n\n# Report exports\n\n# Later").title == "Report exports")
    }

    @Test func headingsInsideCodeFencesAreSkipped() {
        let document = """
            ```sh
            # not a heading
            ```
            ~~~
            # nor this
            ~~~
            # Real title
            """
        #expect(MarkdownOutline(document).title == "Real title")
    }

    @Test func headingSpacingIsTreatedOneWay() {
        #expect(MarkdownOutline("#Title").title == nil)
        #expect(MarkdownOutline("#  Title  ").title == "Title")
        #expect(MarkdownOutline("#\n# Title").title == "Title")
    }
}

@Suite("Sentinels")
struct SentinelTests {
    private static let closing = """
        A small, contained change.

        <!-- workflow_title: Human-readable PR branch naming -->
        <!-- Workflow_Slug = human-readable-pr-branches -->
        <!-- prd_recommended: false -->
        """

    @Test func readsEachKeyedValue() {
        #expect(sentinelValue("workflow_title", in: Self.closing) == "Human-readable PR branch naming")
        #expect(sentinelValue("workflow_slug", in: Self.closing) == "human-readable-pr-branches")
        #expect(sentinelValue("prd_recommended", in: Self.closing) == "false")
    }

    @Test func aMissingOrEmptySentinelIsNil() {
        #expect(sentinelValue("workflow_title", in: "No sentinels here.") == nil)
        #expect(sentinelValue("workflow_title", in: "<!-- workflow_title: -->") == nil)
    }

    @Test func aValueWithoutAClosingCommentRunsToTheEndOfTheLine() {
        #expect(sentinelValue("workflow_title", in: "workflow_title: Report exports\nMore prose.") == "Report exports")
    }

    @Test func onlyWholeSentinelLinesCount() {
        #expect(isSentinelLine("<!-- workflow_title: Report exports -->"))
        #expect(isSentinelLine("  <!-- prd_recommended=true -->  "))
        #expect(!isSentinelLine("A small, contained change."))
        #expect(!isSentinelLine("<!-- a plain comment -->"))
        #expect(!isSentinelLine("Verdict <!-- prd_recommended: true -->"))
    }
}
