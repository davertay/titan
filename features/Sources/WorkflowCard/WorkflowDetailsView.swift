import Design
import SwiftUI
import WorkflowDatabase

struct WorkflowDetailsView: View {
  let title: String
  let number: String
  let nowLine: NowLine
  let kind: Workflow.Kind?
  let labels: [String]
  let repoName: String
  let color: Color

  var body: some View {
    VStack(alignment: .leading, spacing: 6) {
      HStack(spacing: 8) {
        Text(title)
          .font(.system(size: 15.5, weight: .semibold))
          .fixedSize(horizontal: false, vertical: true)
        Text(number)
          .font(.system(size: 13).monospacedDigit())
          .foregroundStyle(Palette.mute)
      }
      NowLineView(nowLine: nowLine, color: color)
      HStack(alignment: .bottom, spacing: 5) {
        FlowLayout(spacing: 5) {
          if let kind {
            ChipView(text: kind.title, weight: .semibold, color: kind.color, background: kind.chipColor)
          }
          ForEach(labels, id: \.self) { label in
            ChipView(text: label)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        Label(repoName, systemImage: "book.closed")
          .labelStyle(RepoLabelStyle())
      }
      .padding(.top, 2)
    }
    .multilineTextAlignment(.leading)
  }
}

private struct RepoLabelStyle: LabelStyle {
  func makeBody(configuration: Configuration) -> some View {
    HStack(spacing: 5) {
      configuration.icon
        .font(.system(size: 11.5, weight: .medium))
        .accessibilityHidden(true)
      configuration.title
        .font(.system(size: 13, weight: .medium))
        .lineLimit(1)
    }
    .foregroundStyle(Palette.mute)
    .frame(height: 23)
  }
}

#if DEBUG
  #Preview("Needs You") {
    WorkflowDetailsView(
      title: "Retry policy for flaky Execute issues",
      number: "#1",
      nowLine: NowLine(
        text: "Design question: should a retry reuse the failed Session or start a clean one?",
        status: .needsYou(.question)
      ),
      kind: .feature,
      labels: ["agent", "reliability"],
      repoName: "hercules",
      color: Palette.needsYou
    )
    .padding()
    .frame(width: 480)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }

  #Preview("Many labels, dark") {
    WorkflowDetailsView(
      title: "Billing export drops rows after DST change",
      number: "#2",
      nowLine: NowLine(text: "Executing issue 2 of 3: regenerate Swift types", status: .running),
      kind: .bug,
      labels: ["agent", "billing", "ci", "ios", "p1", "perf", "reliability", "security", "sync"],
      repoName: "ledger-api",
      color: Palette.running
    )
    .padding()
    .frame(width: 400)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
    .preferredColorScheme(.dark)
  }

  #Preview("No kind or labels") {
    WorkflowDetailsView(
      title: "Move CI to self-hosted runners",
      number: "#4",
      nowLine: NowLine(text: "Merged as PR #273", status: .done),
      kind: nil,
      labels: [],
      repoName: "infra",
      color: Palette.done
    )
    .padding()
    .frame(width: 480)
    .foregroundStyle(Palette.ink)
    .background(Palette.panel)
  }
#endif
