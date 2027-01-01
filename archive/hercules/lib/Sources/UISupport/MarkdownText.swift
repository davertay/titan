import Foundation
import SwiftUI
import Textual

/// Renders a markdown string as block-level rich text using Textual's `StructuredText`. Unlike
/// Apple's inline-only `AttributedString` parsing, this keeps document structure — headings,
/// paragraphs, lists, and fenced code blocks render distinctly — and text stays selectable where
/// the platform supports it.
public struct MarkdownText: View {
    /// The look `MarkdownText` renders with.
    public enum Theme: Sendable, Equatable {
        /// Textual's default theme at the environment font.
        case `default`
        /// The Chat's type system; see ``ChatTheme``.
        case chat
    }

    public let markdown: String
    public let theme: Theme

    public init(_ markdown: String, theme: Theme = .default) {
        self.markdown = markdown
        self.theme = theme
    }

    public var body: some View {
        switch theme {
        case .default:
            structuredText
        case .chat:
            structuredText
                .font(ChatTheme.bodyFont)
                .textual.structuredTextStyle(ChatTheme.Style())
        }
    }

    private var structuredText: some View {
        StructuredText(markdown, parser: Self.parser)
            .textual.textSelection(.enabled)
    }

    /// The block-level Markdown parser `MarkdownText` renders with, whatever the theme. Matches
    /// `StructuredText`'s default full-document parsing; exposed so callers and tests can inspect
    /// the parsed result.
    public static let parser = AttributedStringMarkdownParser(baseURL: nil)

    /// Parses `markdown` into the same block-level `AttributedString` this view renders. Useful for
    /// asserting that document structure (headings, lists, code blocks) survives parsing.
    public static func attributedString(for markdown: String) throws -> AttributedString {
        try parser.attributedString(for: markdown)
    }
}
