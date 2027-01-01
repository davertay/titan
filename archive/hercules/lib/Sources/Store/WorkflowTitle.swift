import Foundation
import SQLiteData

// The window subtitle, which needs `Phase`, lives in WorkflowContainer/WorkflowTitle.swift.

/// The repo a Workflow runs against, by its folder name, or "Workflow" when there's no repo path.
public func workflowRepoName(repoPath: String) -> String {
    repoPath.isEmpty ? "Workflow" : URL(fileURLWithPath: repoPath).lastPathComponent
}

/// The name a Workflow goes by in window titles: its user-editable title, or the bare repo name while it's
/// unnamed.
public func workflowWindowDisplayTitle(repoPath: String, title: String) -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? workflowRepoName(repoPath: repoPath) : trimmed
}

public func workflowListingDisplayTitle(repoPath: String, title: String) -> String {
    let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
    return trimmed.isEmpty ? repoPath : "\(repoPath) - \(trimmed)"
}

extension DatabaseReader {
    /// A one-shot read of the Workflow's ``workflowWindowDisplayTitle(repoPath:title:)``, or the
    /// unnamed-Workflow fallback when its row can't be read.
    public func workflowDisplayTitle(workflowID: UUID) -> String {
        let row = try? read { db in
            try WorkflowRow.where { $0.id.eq(workflowID) }.fetchOne(db)
        }
        return workflowWindowDisplayTitle(repoPath: row?.repoPath ?? "", title: row?.title ?? "")
    }
}
