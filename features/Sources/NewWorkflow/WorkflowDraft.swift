import Foundation
import WorkflowDatabase

/// What the user has entered so far. Nothing is saved until they start the workflow.
struct WorkflowDraft: Equatable, Sendable {
  var emoji: String
  var details = ""
  var kind: Workflow.Kind?
  var attachments: [URL] = []
  var repoID: Repo.ID?
  var baseBranch: String?
  var labels: Set<String> = []
  var agent = AgentSettings()

  /// The first line of `details` with any text on it.
  var summary: String? {
    details.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
  }
}

struct AgentSettings: Equatable, Sendable {
  var model: String?
  var effort: String?

  var title: String? {
    let parts = [model, effort].compactMap(\.self)
    return parts.isEmpty ? nil : parts.joined(separator: ", ")
  }
}

/// What the user can choose from. A field with no options is disabled.
struct DraftOptions: Equatable, Sendable {
  var branches: [String] = []
  var models: [String] = []
  var efforts: [String] = []

  var defaultAgent: AgentSettings { AgentSettings(model: models.first, effort: efforts.first) }
}

#if DEBUG
  extension DraftOptions {
    static let preview = DraftOptions(
      branches: ["main", "origin/main"],
      models: ["Opus 5.6", "Fable 5.2", "Sonnet 5.6", "Haiku 5.5"],
      efforts: ["Low", "Medium", "High", "Max"]
    )
  }
#endif
