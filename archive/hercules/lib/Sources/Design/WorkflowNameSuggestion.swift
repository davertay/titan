import Foundation
import Store

/// The Workflow title and slug the Design agent suggests once the Design Phase finishes, recovered from the
/// `workflow_title` and `workflow_slug` sentinels it appends to its closing message, just above
/// `prd_recommended`:
///
///     <!-- workflow_title: Human-readable PR branch naming -->
///     <!-- workflow_slug: human-readable-pr-branches -->
///
/// Like the `prd_recommended` sentinel it rides the message, never `write_artifact`, and every part of it
/// has a fallback: a missing title is the summary's first `#` heading, and a missing slug is the title's
/// ``slugify(_:)``.
public struct WorkflowNameSuggestion: Hashable, Identifiable, Sendable {
    public let title: String
    /// The part of the branch name after `hercules/`, always run through ``slugify(_:)``.
    public let slug: String

    public var id: Self { self }

    public init(title: String, slug: String) {
        self.title = title
        self.slug = slug
    }

    /// Parses the suggestion from the summary Turn's closing message, falling back on the saved summary.
    /// `nil` when neither yields a title.
    init?(closingMessage: String?, summary: String?) {
        let title = closingMessage.flatMap { sentinelValue("workflow_title", in: $0) }
            ?? summary.flatMap { MarkdownOutline($0).title }
        guard let title else { return nil }
        let slug = closingMessage.flatMap { sentinelValue("workflow_slug", in: $0) }.map(slugify) ?? ""
        self.init(title: title, slug: slug.isEmpty ? slugify(title) : slug)
    }

    /// Whether the Workflow already goes by this name, so there's nothing to offer. Once the slug is locked
    /// the title alone has to match, since the slug can no longer change.
    func isCurrentName(of row: WorkflowRow) -> Bool {
        title == row.title && (row.isBranchPushed || slug == row.slug)
    }
}
