import Design
import SwiftUI

struct CampaignCardView: View {
  let model: CampaignCardModel

  @State
  private var isHovered = false

  private let shape = RoundedRectangle(cornerRadius: 12, style: .circular)

  var body: some View {
    Button {
      model.cardTapped()
    } label: {
      HStack(spacing: 14) {
        Text(model.emoji)
          .font(.system(size: 36))
          .frame(width: 48, height: 48)
          .background(Palette.chip, in: RoundedRectangle(cornerRadius: 10, style: .circular))
          .padding(EdgeInsets(top: -6, leading: -6, bottom: -6, trailing: 0))
          .accessibilityHidden(true)
        VStack(alignment: .leading, spacing: 3) {
          Text(model.title)
            .font(.system(size: 15, weight: .semibold))
          Text(model.repos)
            .font(.system(size: 13))
            .foregroundStyle(Palette.mute)
        }
        .lineLimit(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        status
          .frame(width: 180, alignment: .leading)
      }
      .padding(EdgeInsets(top: 12, leading: 14, bottom: 12, trailing: 14))
      .background(Palette.panel, in: shape)
      .overlay {
        shape.strokeBorder(isHovered ? Palette.mute : Palette.line)
      }
      .contentShape([.interaction, .focusEffect], shape)
    }
    .buttonStyle(.plain)
    .onHover { isHovered = $0 }
  }

  private var status: some View {
    VStack(alignment: .leading, spacing: 5) {
      if let progress = model.progress {
        CampaignProgressBarView(progress: progress)
      }
      TimelineView(.everyMinute) { _ in
        VStack(alignment: .leading, spacing: 3) {
          ForEach(model.statusLines, id: \.self) { Text($0) }
        }
      }
      .font(.system(size: 13))
      .foregroundStyle(Palette.mute)
    }
  }
}

#if DEBUG
  #Preview("Every stage") {
    VStack(spacing: 8) {
      ForEach(Campaign.samples(now: .now)) { campaign in
        CampaignCardView(model: CampaignCardModel(campaign: campaign))
      }
    }
    .padding()
    .frame(width: 720)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }

  #Preview("Awkward content") {
    let campaigns = [
      Campaign(
        id: UUID(),
        emoji: "🐉",
        title: "A long title that keeps going well past the end of the line to show how the card shortens it",
        repoNames: ["field-app", "field-server", "field-web", "ledger-api", "docs-site", "infra", "hercules"],
        stage: .building(Campaign.WorkflowProgress(done: 9, running: 4, total: 24))
      ),
      Campaign(
        id: UUID(),
        emoji: "🛰️",
        title: "Just started",
        repoNames: [],
        stage: .designing(decisions: 1, fog: .things(0), lastTalked: .now)
      ),
      Campaign(
        id: UUID(),
        emoji: "🏝️",
        title: "Parked before it had workflows",
        repoNames: ["infra"],
        stage: .parked(Campaign.WorkflowProgress(), since: .now.addingTimeInterval(-500 * 24 * 60 * 60))
      ),
    ]
    VStack(spacing: 8) {
      ForEach(campaigns) { campaign in
        CampaignCardView(model: CampaignCardModel(campaign: campaign))
      }
    }
    .padding()
    .frame(width: 560)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }
#endif
