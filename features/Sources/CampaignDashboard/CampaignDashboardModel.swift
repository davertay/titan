import Dependencies
import Foundation
import Observation
import WindowData

@MainActor
@Observable
public final class CampaignDashboardModel {
  let sections: [CampaignSection]

  @ObservationIgnored
  @Dependency(\.uuid)
  private var uuid

  /// Shows made-up campaigns.
  public convenience init() {
    @Dependency(\.date.now)
    var now
    self.init(campaigns: Campaign.samples(now: now))
  }

  public init(campaigns: [Campaign]) {
    let cards = Dictionary(grouping: campaigns, by: \.stage.sectionName)
    sections = CampaignSection.Name.allCases.compactMap { name in
      cards[name].map { CampaignSection(name: name, cards: $0.map(CampaignCardModel.init)) }
    }
  }

  func newCampaignButtonTapped(openWindow: (NewCampaignWindowData) -> Void) {
    openWindow(NewCampaignWindowData(id: uuid()))
  }
}
