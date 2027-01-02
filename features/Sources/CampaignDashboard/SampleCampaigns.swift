import Foundation

extension Campaign {
  /// Stands in for stored campaigns until there is a database table for them.
  static func samples(now: Date) -> [Campaign] {
    let day: TimeInterval = 24 * 60 * 60
    return [
      Campaign(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000001")!,
        emoji: "🏔️",
        title: "Field notes for teams",
        repoNames: ["field-app", "field-server", "field-web", "ledger-api"],
        stage: .designing(decisions: 20, fog: .things(3), lastTalked: now.addingTimeInterval(-day))
      ),
      Campaign(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000002")!,
        emoji: "🪐",
        title: "Plugins for Hercules",
        repoNames: ["hercules"],
        stage: .designing(decisions: 4, fog: .mostly, lastTalked: now.addingTimeInterval(-9 * day))
      ),
      Campaign(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000003")!,
        emoji: "🌉",
        title: "Multi-currency ledger",
        repoNames: ["ledger-api", "docs-site"],
        stage: .building(WorkflowProgress(done: 3, running: 2, total: 7))
      ),
      Campaign(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000004")!,
        emoji: "🧊",
        title: "Replace the map engine",
        repoNames: ["field-app"],
        stage: .parked(WorkflowProgress(done: 1, total: 5), since: now.addingTimeInterval(-45 * day))
      ),
      Campaign(
        id: UUID(uuidString: "00000000-0000-0000-0000-000000000005")!,
        emoji: "🏯",
        title: "CI we don’t think about",
        repoNames: ["infra"],
        stage: .done(WorkflowProgress(done: 4, total: 4))
      ),
    ]
  }
}
