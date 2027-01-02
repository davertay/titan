import DraftForm
import Foundation

/// What the user has entered so far. Nothing is saved until they start the campaign.
struct CampaignDraft: DraftContent {
  var emoji: String
  var details = ""
  var attachments: [URL] = []
  var repoNames: Set<String> = []
  var labels: Set<String> = []
  var agent = AgentSettings()
  var origin: OriginWorkflow?
}

/// A workflow that grew too big, which the campaign picks up from.
struct OriginWorkflow: Equatable, Sendable {
  enum Outcome: Equatable, Sendable {
    case carriesOn
    case parked
  }

  let number: Int
  let title: String
  /// What the workflow set out to do, to finish the phrase "carries on with".
  let scope: String
  let decisions: Int
  var outcome = Outcome.carriesOn
}

/// What the user can choose from.
struct CampaignOptions: Equatable, Sendable {
  var repoNames: [String] = []
  var labels: [String] = []
  var agent = AgentOptions()
}

extension CampaignOptions {
  /// Stands in for stored repos and labels until campaigns have a database table.
  static let sample = CampaignOptions(
    repoNames: ["docs-site", "field-app", "field-server", "field-web", "hercules", "infra", "ledger-api"],
    labels: ["agent", "billing", "ios", "perf", "reliability", "security", "sync"],
    agent: .sample
  )
}
