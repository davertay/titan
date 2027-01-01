import Foundation
import SQLiteData

// The pull request Validate opens for a Workflow's branch, kept on the Workflow's own row so the header
// every Phase shows can observe it.

extension DatabaseWriter {
    /// Records the pull request opened for the Workflow's branch, replacing any earlier one.
    public func setPullRequest(workflowID: UUID, number: Int, url: URL, now: Date) throws {
        try write { db in
            try WorkflowRow
                .where { $0.id.eq(workflowID) }
                .update {
                    $0.pullRequestNumber = #bind(number)
                    $0.pullRequestURL = #bind(url.absoluteString)
                    $0.updatedAt = now
                }
                .execute(db)
        }
    }

    /// Records the commit the remote-tracking ref points at after Validate pushed the branch.
    public func setPushedCommit(workflowID: UUID, sha: String, now: Date) throws {
        try write { db in
            try WorkflowRow
                .where { $0.id.eq(workflowID) }
                .update {
                    $0.pushedCommit = #bind(sha)
                    $0.updatedAt = now
                }
                .execute(db)
        }
    }
}

extension WorkflowRow {
    /// The Workflow's pull request, once one is opened.
    public var pullRequest: URL? {
        pullRequestURL.flatMap(URL.init(string:))
    }
}
