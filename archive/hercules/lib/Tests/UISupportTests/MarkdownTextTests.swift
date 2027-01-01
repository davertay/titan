import Foundation
import Testing

@testable import UISupport

@Suite("MarkdownText")
struct MarkdownTextTests {

    /// The presentation-intent kinds (as their string descriptions) across every run, which lets us
    /// assert that block structure survived parsing rather than collapsing into one inline run.
    private func intentKinds(_ markdown: String) throws -> [String] {
        try MarkdownText.attributedString(for: markdown)
            .runs
            .compactMap(\.presentationIntent)
            .flatMap(\.components)
            .map { "\($0.kind)" }
    }

    @Test("Block markdown keeps document structure rather than flattening to one run")
    func preservesBlockStructure() throws {
        let kinds = try intentKinds(
            """
            # Heading

            A paragraph of text.

            - first
            - second

            ```swift
            let x = 1
            ```
            """
        )
        #expect(kinds.contains { $0.contains("header") })
        #expect(kinds.contains { $0.contains("paragraph") })
        #expect(kinds.contains { $0.contains("listItem") })
        #expect(kinds.contains { $0.contains("codeBlock") })
    }

    @Test(#"GFM task-list lines render as a list, not literal "- [ ]" text"#)
    func taskListBecomesList() throws {
        let kinds = try intentKinds(
            """
            - [ ] todo
            - [x] done
            """
        )
        #expect(kinds.contains { $0.contains("unorderedList") })
        #expect(kinds.contains { $0.contains("listItem") })
    }

    @Test("A chat reply keeps heading, list, bold, inline code and fenced code distinct")
    func chatReplyKeepsStructure() throws {
        let reply = """
            ## Plan

            - read **the** issue
            - run `make test`

            ```sh
            make build
            ```
            """
        let markdown = MarkdownText(reply, theme: .chat)
        let parsed = try MarkdownText.attributedString(for: markdown.markdown)
        let kinds = parsed.runs
            .compactMap(\.presentationIntent)
            .flatMap(\.components)
            .map { "\($0.kind)" }
        let inline = parsed.runs.compactMap(\.inlinePresentationIntent)

        #expect(markdown.theme == .chat)
        #expect(kinds.contains { $0.contains("header") })
        #expect(kinds.contains { $0.contains("listItem") })
        #expect(kinds.contains { $0.contains("codeBlock") })
        #expect(inline.contains { $0.contains(.stronglyEmphasized) })
        #expect(inline.contains { $0.contains(.code) })
    }
}

@Suite("ChatTheme")
struct ChatThemeTests {

    @Test("Body is 14pt with 13pt code and semibold strong")
    func bodyMetrics() {
        #expect(ChatTheme.bodySize == 14)
        #expect(ChatTheme.codeSize == 13)
        #expect(ChatTheme.strongWeight == .semibold)
        #expect(ChatTheme.paragraphSpacing == 8)
        #expect(ChatTheme.secondarySize == 12)
    }

    @Test("Headings step down modestly and never drop below the body size")
    func headingRamp() {
        let sizes = ChatTheme.headingSizes
        #expect(sizes.count == 6)
        #expect(sizes == sizes.sorted(by: >))
        #expect(sizes.allSatisfy { $0 >= ChatTheme.bodySize && $0 <= 17 })
    }

    @Test("Line spacing yields about a 1.3 line height")
    func lineHeight() {
        #expect(ChatTheme.lineHeight == 1.3)
        #expect(ChatTheme.lineSpacingScale > 0)
    }
}
