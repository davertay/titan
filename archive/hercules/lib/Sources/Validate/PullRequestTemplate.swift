import Foundation
import Store

/// The title and body of the pull request Validate opens, filled in from the Workflow's own documents
/// with no agent call.
///
/// The source document is the hidden PRD when the Workflow has one, otherwise the Design summary: a
/// Workflow that took the small path writes no PRD. The title is the Workflow's own title, or without one
/// the document's first `#` heading, or failing that the repository's name. The body is the document's
/// Summary section (or, without one, its opening paragraph), then the Workflow's Issues, then the
/// Summaries its reviewers handed back.
struct PullRequestTemplate: Equatable {
    /// A Summary a reviewer handed back, under the Persona's title.
    struct Review: Equatable {
        var title: String
        var summary: String
    }

    var title: String
    var body: String

    init(
        prd: String?, designSummary: String?, workflowTitle: String, repoName: String,
        issueTitles: [String], reviews: [Review]
    ) {
        let document = (prd ?? designSummary).map(MarkdownOutline.init)
        let workflowTitle = workflowTitle.trimmingCharacters(in: .whitespacesAndNewlines)
        title = workflowTitle.isEmpty ? document?.title ?? repoName : workflowTitle

        var sections: [String] = []
        if let overview = document.flatMap({ $0.section(named: "Summary") ?? $0.openingParagraph }) {
            sections.append(overview)
        }
        if !issueTitles.isEmpty {
            sections.append((["## Issues", ""] + issueTitles.map { "- \($0)" }).joined(separator: "\n"))
        }
        if !reviews.isEmpty {
            sections.append((["## Reviews"] + reviews.map { "### \($0.title)\n\n\($0.summary)" }).joined(separator: "\n\n"))
        }
        body = sections.joined(separator: "\n\n")
    }
}
