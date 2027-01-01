import Store
import SwiftUI
import UISupport

/// A halt banner above the graph when a run stopped on a failed Issue: names the Issue, lets the user
/// jump to it, and offers a one-tap retry that resumes the run from there — disabled while an Open
/// Session Turn holds the worktree.
struct HaltBanner: View {
    let issue: IssueRow
    let reason: String?
    var canRetry = true
    let onSelect: () -> Void
    let onRetry: () -> Void

    var body: some View {
        PhaseBanner(
            systemImage: "exclamationmark.octagon.fill",
            tint: .red,
            headline: "Run halted at Issue #\(issue.number) — \(issue.title)",
            detail: reason,
            detailLineLimit: 2
        ) {
            Button("Show", action: onSelect)
            Button("Retry", action: onRetry)
                .buttonStyle(.borderedProminent)
                .disabled(!canRetry)
        }
    }
}

#if DEBUG
private func previewIssue(_ number: Int, _ title: String) -> IssueRow {
    IssueRow(id: UUID(), workflowID: UUID(), number: number, title: title, createdAt: .now, updatedAt: .now)
}

#Preview("Halt (failed)") {
    HaltBanner(
        issue: previewIssue(6, "Wire end-to-end"),
        reason: "The agent produced no commit and made no changes.",
        onSelect: {},
        onRetry: {}
    )
    .frame(width: 640)
    .padding()
}
#endif
