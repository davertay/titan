import Design
import SwiftUI

/// One segment per workflow.
struct CampaignProgressBarView: View {
  let progress: Campaign.WorkflowProgress

  var body: some View {
    HStack(spacing: 3) {
      ForEach(0..<progress.total, id: \.self) { index in
        RoundedRectangle(cornerRadius: 2)
          .fill(color(at: index))
      }
    }
    .frame(height: 6)
    .accessibilityElement()
    .accessibilityLabel("\(progress.done) done, \(progress.running) running, \(progress.total) in total")
  }

  private func color(at index: Int) -> Color {
    if index < progress.done {
      Palette.done
    } else if index < progress.done + progress.running {
      Palette.running
    } else {
      Palette.line
    }
  }
}

#if DEBUG
  #Preview {
    VStack(spacing: 12) {
      CampaignProgressBarView(progress: Campaign.WorkflowProgress(total: 3))
      CampaignProgressBarView(progress: Campaign.WorkflowProgress(done: 3, running: 2, total: 7))
      CampaignProgressBarView(progress: Campaign.WorkflowProgress(done: 9, running: 4, total: 24))
      CampaignProgressBarView(progress: Campaign.WorkflowProgress(done: 4, total: 4))
    }
    .frame(width: 160)
    .padding()
    .background(Palette.panel)
  }
#endif
