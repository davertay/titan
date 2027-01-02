import DraftForm
import Foundation
import WorkflowDatabase

/// What the user has entered so far. Nothing is saved until they start the workflow.
struct WorkflowDraft: DraftContent {
  var emoji: String
  var details = ""
  var kind: Workflow.Kind?
  var attachments: [URL] = []
  var repoID: Repo.ID?
  var baseBranch: String?
  var labels: Set<String> = []
  var agent = AgentSettings()
}

/// What the user can choose from. A field with no options is disabled.
struct DraftOptions: Equatable, Sendable {
  var branches: [String] = []
  var agent = AgentOptions()
}

#if DEBUG
  extension DraftOptions {
    static let preview = DraftOptions(branches: ["main", "origin/main"], agent: .sample)
  }
#endif
