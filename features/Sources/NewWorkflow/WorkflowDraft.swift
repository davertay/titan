import Foundation
import WorkflowDatabase

/// What the user has entered so far. Nothing is saved until they start the workflow.
struct WorkflowDraft: Equatable, Sendable {
  var emoji: String
  var details = ""
  var kind: Workflow.Kind?
  var attachments: [URL] = []
  var repoID: Repo.ID?
  var baseBranch = Self.placeholderBranches[0]
  var labels: Set<String> = []
  var agent = AgentSettings()

  /// The first line of `details` with any text on it.
  var summary: String? {
    details.split(whereSeparator: \.isNewline)
      .map { $0.trimmingCharacters(in: .whitespaces) }
      .first { !$0.isEmpty }
  }
}

// Stand-ins until the real values can be loaded.
extension WorkflowDraft {
  static let placeholderBranches = ["main", "origin/main"]
}

struct AgentSettings: Equatable, Sendable {
  enum Effort: String, CaseIterable, Sendable {
    case low = "Low"
    case medium = "Medium"
    case high = "High"
    case max = "Max"
  }

  static let placeholderModels = ["Opus 5.6", "Fable 5.2", "Sonnet 5.6", "Haiku 5.5"]

  var model = Self.placeholderModels[0]
  var effort = Effort.high

  var title: String { "\(model), \(effort.rawValue)" }
}
