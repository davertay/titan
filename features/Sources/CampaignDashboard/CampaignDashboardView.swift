import Design
import SwiftUI

public struct CampaignDashboardView: View {
  private let model: CampaignDashboardModel

  @Environment(\.openWindow)
  private var openWindow

  public init(model: CampaignDashboardModel) {
    self.model = model
  }

  public var body: some View {
    Group {
      if model.sections.isEmpty {
        ContentUnavailableView(
          "No Campaigns",
          systemImage: "map",
          description: Text("Start one for an idea that’s too big for a single Workflow.")
        )
      } else {
        campaigns
      }
    }
    .frame(minWidth: 560, maxWidth: .infinity, minHeight: 320, maxHeight: .infinity)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
    .toolbar {
      ToolbarItem(placement: .primaryAction) {
        Button {
          model.newCampaignButtonTapped { openWindow(value: $0) }
        } label: {
          Label("New Campaign", systemImage: "plus")
            .labelStyle(.titleAndIcon)
        }
        .buttonStyle(.borderedProminent)
        .tint(Palette.needsYou)
        .help("Plan something too big for a single Workflow")
      }
    }
  }

  private var campaigns: some View {
    ScrollView {
      LazyVStack(alignment: .leading, spacing: 24) {
        ForEach(model.sections) { section in
          VStack(alignment: .leading, spacing: 8) {
            Text(section.name.title)
              .font(.system(size: 14, weight: .semibold))
              .accessibilityAddTraits(.isHeader)
            ForEach(section.cards) { card in
              CampaignCardView(model: card)
            }
          }
        }
      }
      .frame(maxWidth: 820)
      .padding(.horizontal, 30)
      .padding(.vertical, 20)
      .frame(maxWidth: .infinity)
    }
  }
}

#if DEBUG
  #Preview("Sample data") {
    CampaignDashboardView(model: CampaignDashboardModel())
      .frame(width: 960, height: 640)
  }

  #Preview("Dark") {
    CampaignDashboardView(model: CampaignDashboardModel())
      .frame(width: 960, height: 640)
      .preferredColorScheme(.dark)
  }

  #Preview("Empty") {
    CampaignDashboardView(model: CampaignDashboardModel(campaigns: []))
      .frame(width: 960, height: 480)
  }
#endif
