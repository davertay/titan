import Foundation
import RegexBuilder

/// Just enough of a Markdown document's structure to read a title and sections from the Workflow's own
/// documents: its headings and paragraphs, ignoring anything inside a fenced code block, so a `#` comment
/// in a shell snippet isn't taken for a heading.
public struct MarkdownOutline {
    private enum Line {
        case heading(level: Int, text: String)
        case text(String)
    }

    private let lines: [Line]

    public init(_ document: String) {
        var lines: [Line] = []
        var inFence = false
        for raw in document.components(separatedBy: .newlines) {
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~") {
                inFence.toggle()
                lines.append(.text(raw))
            } else if !inFence, let heading = Self.heading(trimmed) {
                lines.append(heading)
            } else {
                lines.append(.text(raw))
            }
        }
        self.lines = lines
    }

    /// The first `#` heading's text.
    public var title: String? {
        lines.lazy.compactMap { line -> String? in
            guard case .heading(1, let text) = line, !text.isEmpty else { return nil }
            return text
        }.first
    }

    /// The text under the heading named `name`, up to the next heading at the same level or above, or
    /// `nil` when there is no such heading or nothing under it.
    public func section(named name: String) -> String? {
        guard let start = lines.firstIndex(where: {
            guard case .heading(let level, let text) = $0 else { return false }
            return level > 1 && text.caseInsensitiveCompare(name) == .orderedSame
        }), case .heading(let level, _) = lines[start] else { return nil }

        var body: [String] = []
        for line in lines[(start + 1)...] {
            switch line {
            case .heading(let next, _) where next <= level: return Self.trimmed(body)
            case .heading(let next, let text): body.append(String(repeating: "#", count: next) + " " + text)
            case .text(let text): body.append(text)
            }
        }
        return Self.trimmed(body)
    }

    /// The first paragraph of text, wherever it falls among the headings.
    public var openingParagraph: String? {
        var paragraph: [String] = []
        for line in lines {
            switch line {
            case .text(let text) where !text.trimmingCharacters(in: .whitespaces).isEmpty:
                paragraph.append(text)
            default:
                if !paragraph.isEmpty { return Self.trimmed(paragraph) }
            }
        }
        return Self.trimmed(paragraph)
    }

    /// `## Problem Statement` → level 2, `Problem Statement`. Up to six `#`s, then a space or nothing.
    private static func heading(_ line: String) -> Line? {
        let level = line.prefix { $0 == "#" }.count
        guard (1...6).contains(level) else { return nil }
        let rest = line.dropFirst(level)
        guard rest.isEmpty || rest.first == " " else { return nil }
        return .heading(level: level, text: rest.trimmingCharacters(in: .whitespaces))
    }

    /// `lines` joined, without the blank lines around them, or `nil` when nothing is left.
    private static func trimmed(_ lines: [String]) -> String? {
        let text = lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
        return text.isEmpty ? nil : text
    }
}

/// The value of the first `key` sentinel in `text`, such as `false` from `<!-- prd_recommended: false -->`,
/// or `nil` when the text carries no such sentinel or an empty one. Matched leniently, so a lightly reworded
/// closing line still parses: any surrounding text, `:` or `=`, any casing of the key, and the value runs to
/// the closing `-->` or the end of the line.
public func sentinelValue(_ key: String, in text: String) -> String? {
    let regex = Regex {
        key
        /\s*[:=]\s*(.*?)\s*(?:-->|$)/
    }.ignoresCase().anchorsMatchLineEndings()
    guard let match = text.firstMatch(of: regex) else { return nil }
    let value = match.output.1.trimmingCharacters(in: .whitespaces)
    return value.isEmpty ? nil : value
}

/// Whether `line` is nothing but a `<!-- key: value -->` sentinel, so it can be stripped from prose shown to
/// the user.
public func isSentinelLine(_ line: String) -> Bool {
    line.wholeMatch(of: /\s*<!--\s*\w+\s*[:=].*-->\s*/) != nil
}
