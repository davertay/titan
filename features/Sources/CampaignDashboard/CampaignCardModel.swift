import Dependencies
import Foundation
import Observation

@MainActor
@Observable
final class CampaignCardModel: Identifiable {
  let campaign: Campaign

  @ObservationIgnored
  @Dependency(\.calendar)
  private var calendar
  @ObservationIgnored
  @Dependency(\.date.now)
  private var now
  @ObservationIgnored
  @Dependency(\.locale)
  private var locale

  init(campaign: Campaign) {
    self.campaign = campaign
  }

  nonisolated var id: Campaign.ID { campaign.id }
  var emoji: String { campaign.emoji }
  var title: String { campaign.title }
  var repos: String { campaign.repoNames.isEmpty ? "No repos yet" : campaign.repoNames.joined(separator: ", ") }

  /// Nil until there are workflows to show.
  var progress: Campaign.WorkflowProgress? {
    switch campaign.stage {
    case .designing: nil
    case .building(let progress), .parked(let progress, _), .done(let progress): progress.total > 0 ? progress : nil
    }
  }

  /// Relative to the current date, so read it again to refresh it.
  var statusLines: [String] {
    switch campaign.stage {
    case .designing(let decisions, let fog, let lastTalked):
      [
        [count(decisions, "decision"), description(of: fog)].compactMap(\.self).joined(separator: ", "),
        "Last talked \(daysAgo(lastTalked))",
      ]
    case .building(let progress):
      ["\(progress.done) of \(count(progress.total, "Workflow")) done"]
    case .parked(_, let since):
      ["Parked in \(month(since))"]
    case .done(let progress):
      [count(progress.total, "Workflow")]
    }
  }

  func cardTapped() {}

  private func description(of fog: Campaign.Fog) -> String? {
    switch fog {
    case .things(0): nil
    case .things(let things): "\(count(things, "thing")) foggy"
    case .mostly: "mostly fog"
    }
  }

  private func count(_ count: Int, _ noun: String) -> String {
    "\(count) \(noun)\(count == 1 ? "" : "s")"
  }

  private func daysAgo(_ date: Date) -> String {
    let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: date), to: calendar.startOfDay(for: now)).day ?? 0
    let formatter = RelativeDateTimeFormatter()
    formatter.dateTimeStyle = .named
    formatter.locale = locale
    return formatter.localizedString(from: DateComponents(day: -days))
  }

  /// Adds the year once the month alone would be ambiguous.
  private func month(_ date: Date) -> String {
    let months = calendar.dateComponents([.month], from: date, to: now).month ?? 0
    var style = Date.FormatStyle(locale: locale, calendar: calendar, timeZone: calendar.timeZone).month(.wide)
    if months >= 11 {
      style = style.year()
    }
    return date.formatted(style)
  }
}
