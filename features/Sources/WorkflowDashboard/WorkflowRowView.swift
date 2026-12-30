import Dependencies
import Design
import Foundation
import SwiftUI
import WorkflowDatabase

struct WorkflowRowView: View {
  let row: WorkflowRow

  var body: some View {
    HStack(spacing: 8) {
      Text(row.workflow.emoji)
        .font(.system(size: 20))
        .accessibilityHidden(true)
      Text(row.workflow.title)
        .font(.system(size: 15.5, weight: .semibold))
      Text(verbatim: "#\(row.workflow.number)")
        .font(.system(size: 13).monospacedDigit())
        .foregroundStyle(Palette.mute)
    }
    .accessibilityElement(children: .combine)
  }
}

#if DEBUG
  extension WorkflowRow {
    static let preview = WorkflowRow(
      workflow: Workflow(
        id: UUID(1),
        number: 6,
        emoji: "🐝",
        title: "Rate-limit dashboard API",
        repoID: UUID(1),
        status: .running,
        phase: .execute,
        nowLine: "Executing issue 4 of 7: token bucket middleware",
        spend: 5.60,
        turns: 93,
        host: "Sprite",
        updatedAt: Date(timeIntervalSince1970: 1_234_567_890)
      ),
      repoName: "ledger-api",
      labels: ["security"]
    )
  }

  #Preview {
    WorkflowRowView(row: .preview)
      .padding()
  }
#endif
