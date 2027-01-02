import Dependencies
import Foundation
import Testing
import WindowData

@testable import CampaignDashboard

@MainActor
@Suite
struct CampaignDashboardModelTests {
  @Test
  func sectionsFollowTheStagesAndSkipEmptyOnes() {
    let model = CampaignDashboardModel(campaigns: [
      campaign("Done", .done(.init(done: 1, total: 1))),
      campaign("First", .designing(decisions: 0, fog: .mostly, lastTalked: now)),
      campaign("Second", .designing(decisions: 0, fog: .mostly, lastTalked: now)),
    ])
    #expect(model.sections.map(\.name) == [.designing, .done])
    #expect(model.sections.first?.cards.map(\.title) == ["First", "Second"])
  }

  @Test
  func samplesCoverEveryStage() {
    let model = withDependencies {
      $0.date.now = now
    } operation: {
      CampaignDashboardModel()
    }
    #expect(model.sections.map(\.name) == CampaignSection.Name.allCases)
  }

  @Test
  func eachNewCampaignOpensItsOwnWindow() {
    let model = withDependencies {
      $0.uuid = .incrementing
    } operation: {
      CampaignDashboardModel(campaigns: [])
    }
    var opened: [NewCampaignWindowData] = []
    model.newCampaignButtonTapped { opened.append($0) }
    model.newCampaignButtonTapped { opened.append($0) }
    #expect(opened == [NewCampaignWindowData(id: UUID(0)), NewCampaignWindowData(id: UUID(1))])
  }

  @Test
  func designingShowsDecisionsFogAndWhenTheyLastTalked() {
    #expect(
      lines(.designing(decisions: 20, fog: .things(3), lastTalked: daysAgo(1))) == ["20 decisions, 3 things foggy", "Last talked yesterday"]
    )
    #expect(lines(.designing(decisions: 4, fog: .mostly, lastTalked: daysAgo(9))) == ["4 decisions, mostly fog", "Last talked 9 days ago"])
    #expect(lines(.designing(decisions: 1, fog: .things(0), lastTalked: now)) == ["1 decision", "Last talked today"])
  }

  @Test
  func yesterdayIsTheCalendarDayBefore() {
    // `now` is 23:31, so this is under 24 hours ago, then just over a minute into today.
    #expect(lines(.designing(decisions: 0, fog: .mostly, lastTalked: now.addingTimeInterval(-23.6 * 60 * 60))).last == "Last talked yesterday")
    #expect(lines(.designing(decisions: 0, fog: .mostly, lastTalked: now.addingTimeInterval(-23.5 * 60 * 60))).last == "Last talked today")
  }

  @Test
  func otherStagesShowWorkflows() {
    #expect(lines(.building(.init(done: 3, running: 2, total: 7))) == ["3 of 7 Workflows done"])
    #expect(lines(.done(.init(done: 1, total: 1))) == ["1 Workflow"])
    #expect(lines(.parked(.init(), since: daysAgo(90))) == ["Parked in November"])
    #expect(lines(.parked(.init(), since: daysAgo(400))) == ["Parked in January 2008"])
  }

  @Test
  func progressIsHiddenUntilThereAreWorkflows() {
    #expect(card(.parked(.init(), since: now)).progress == nil)
    #expect(card(.building(.init(total: 2))).progress == .init(total: 2))
  }

  /// 2009-02-13 23:31:30 UTC
  private let now = Date(timeIntervalSince1970: 1_234_567_890)

  private func daysAgo(_ days: Double) -> Date { now.addingTimeInterval(-days * 24 * 60 * 60) }

  private func campaign(_ title: String, _ stage: Campaign.Stage) -> Campaign {
    Campaign(id: UUID(), emoji: "🏔️", title: title, repoNames: [], stage: stage)
  }

  private func card(_ stage: Campaign.Stage) -> CampaignCardModel {
    withDependencies {
      $0.date.now = now
      $0.locale = Locale(identifier: "en_US")
      $0.calendar = Calendar(identifier: .gregorian)
      $0.calendar.timeZone = .gmt
    } operation: {
      CampaignCardModel(campaign: campaign("", stage))
    }
  }

  private func lines(_ stage: Campaign.Stage) -> [String] { card(stage).statusLines }
}
