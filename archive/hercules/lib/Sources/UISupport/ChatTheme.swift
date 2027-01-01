import SwiftUI
import Textual

/// The Chat's type system: the sizes, weights and spacing replies and prompts render at through
/// ``MarkdownText`` with the ``MarkdownText/Theme/chat`` theme, plus the secondary style the
/// tool-call lines, activity chips and action lines use. Lives beside `MarkdownText` so the Execute
/// and Validate inspectors can adopt it without duplicating it.
public enum ChatTheme {
    /// Body text size, in points.
    public static let bodySize: CGFloat = 14
    /// Line height as a multiple of the body size.
    public static let lineHeight: CGFloat = 1.3
    /// Space above each paragraph, in points.
    public static let paragraphSpacing: CGFloat = 8
    /// The weight bold spans render at. Semibold rather than `.bold`, which blooms at body size.
    public static let strongWeight: Font.Weight = .semibold
    /// Inline and fenced code size, in points.
    public static let codeSize: CGFloat = 13
    /// Heading sizes for levels 1–6, in points: stepped modestly from just above the body size.
    public static let headingSizes: [CGFloat] = [17, 16, 15, 14, 14, 14]
    /// Secondary row size (tool-call lines, activity chips, action lines), in points.
    public static let secondarySize: CGFloat = 12

    /// The body font replies and prompts render at.
    public static var bodyFont: Font { .system(size: bodySize) }
    /// The secondary rows' font: 12pt with monospaced digits so ticking counts don't jitter.
    public static var secondaryFont: Font { .system(size: secondarySize).monospacedDigit() }

    /// SF's natural line height is about 1.19× its point size; the difference to `lineHeight` is
    /// added as line spacing, as a fraction of the font size so it tracks headings and code too.
    static let lineSpacingScale: CGFloat = lineHeight - 1.19

    /// The Textual style bundling the chat theme's block and inline styles; everything not
    /// overridden here (block quotes, list items and markers, tables, breaks) is Textual's default.
    struct Style: StructuredText.Style {
        let inlineStyle = InlineStyle.default
            .code(.monospaced, .fontScale(codeSize / bodySize))
            .strong(.fontWeight(strongWeight))
        let headingStyle = Heading()
        let paragraphStyle = Paragraph()
        let blockQuoteStyle: StructuredText.DefaultBlockQuoteStyle = .default
        let codeBlockStyle = CodeBlock()
        let listItemStyle: StructuredText.DefaultListItemStyle = .default
        let unorderedListMarker: StructuredText.SymbolListMarker = .disc
        let orderedListMarker: StructuredText.DecimalListMarker = .decimal
        let tableStyle: StructuredText.DefaultTableStyle = .default
        let tableCellStyle: StructuredText.DefaultTableCellStyle = .default
        let thematicBreakStyle: StructuredText.DividerThematicBreakStyle = .divider
    }

    struct Paragraph: StructuredText.ParagraphStyle {
        func makeBody(configuration: Configuration) -> some View {
            configuration.label
                .textual.lineSpacing(.fontScaled(lineSpacingScale))
                .textual.blockSpacing(.init(top: paragraphSpacing))
        }
    }

    struct Heading: StructuredText.HeadingStyle {
        func makeBody(configuration: Configuration) -> some View {
            let size = headingSizes[min(max(configuration.headingLevel, 1), headingSizes.count) - 1]
            configuration.label
                .textual.fontScale(size / bodySize)
                .textual.lineSpacing(.fontScaled(lineSpacingScale))
                .textual.blockSpacing(.init(top: 14, bottom: 2))
                .fontWeight(strongWeight)
        }
    }

    /// Fenced code at the code size in a subtle, borderless background block.
    struct CodeBlock: StructuredText.CodeBlockStyle {
        func makeBody(configuration: Configuration) -> some View {
            Overflow {
                configuration.label
                    .textual.lineSpacing(.fontScaled(lineSpacingScale))
                    .textual.fontScale(codeSize / bodySize)
                    .fixedSize(horizontal: false, vertical: true)
                    .monospaced()
                    .padding(.vertical, 8)
                    .padding(.horizontal, 10)
            }
            .background(Color.primary.opacity(0.05))
            .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
            .textual.blockSpacing(.init(top: paragraphSpacing))
        }
    }
}
