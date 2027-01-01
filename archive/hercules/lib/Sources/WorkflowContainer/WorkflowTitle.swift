import Foundation
import Store

// The rest of the Workflow title helpers live in Store/WorkflowTitle.swift; only the subtitle, which needs
// `Phase`, stays here.

public func workflowWindowDisplaySubtitle(repoPath: String, phase: Phase?) -> String {
    let repoName = workflowRepoName(repoPath: repoPath)
    if let phaseTitle = phase?.title {
        return "\(repoName)::\(phaseTitle)"
    } else {
        return repoName
    }
}
