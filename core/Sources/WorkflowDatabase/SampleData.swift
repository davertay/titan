#if DEBUG
  import Dependencies
  import Foundation
  import SQLiteData

  extension DependencyValues {
    /// Fills an empty throwaway database with sample workflows, dated relative to `date.now`.
    public func seedDatabaseForPreviews() throws {
      let now = date.now
      try defaultDatabase.write { db in
        try db.seed {
          Repo(id: UUID(1), name: "hercules")
          Repo(id: UUID(2), name: "ledger-api")
          Repo(id: UUID(3), name: "field-app")
          Repo(id: UUID(4), name: "infra")
          Repo(id: UUID(5), name: "docs-site")

          Workflow(
            id: UUID(1),
            number: 1,
            emoji: "🦊",
            title: "Retry policy for flaky Execute issues",
            repoID: UUID(1),
            kind: .feature,
            status: .needsYou(.question),
            phase: .design,
            nowLine: "Design question: should a retry reuse the failed Session or start a clean one?",
            spend: 2.40,
            turns: 18,
            host: "Laptop",
            updatedAt: now.addingTimeInterval(-42 * minute)
          )
          WorkflowLabel(workflowID: UUID(1), label: "agent")
          WorkflowLabel(workflowID: UUID(1), label: "reliability")

          Workflow(
            id: UUID(2),
            number: 2,
            emoji: "🐙",
            title: "Billing export drops rows after DST change",
            repoID: UUID(2),
            kind: .bug,
            status: .needsYou(.flaggedReview),
            phase: .review,
            nowLine: "Flagged Review: touches a data migration (0042_tz_backfill)",
            issueProgress: Workflow.IssueProgress(completed: 6, total: 6),
            linesChanged: Workflow.LinesChanged(added: 418, removed: 96),
            spend: 11.85,
            turns: 72,
            host: "Sprite",
            agentSeconds: 192 * 60,
            updatedAt: now.addingTimeInterval(-95 * minute)
          )
          WorkflowLabel(workflowID: UUID(2), label: "billing")
          WorkflowLabel(workflowID: UUID(2), label: "p1")

          Workflow(
            id: UUID(3),
            number: 3,
            emoji: "🦉",
            title: "Offline sync for field notes",
            repoID: UUID(3),
            kind: .feature,
            status: .needsYou(.parkedDiscovery),
            phase: .execute,
            nowLine: "Parked discovery: conflict rule for edits made on two devices isn't in the Design. New Design session opened.",
            issueProgress: Workflow.IssueProgress(completed: 4, total: 9),
            linesChanged: Workflow.LinesChanged(added: 612, removed: 40),
            spend: 7.10,
            turns: 102,
            host: "Sprite",
            agentSeconds: 125 * 60,
            updatedAt: now.addingTimeInterval(-3 * hour)
          )
          WorkflowLabel(workflowID: UUID(3), label: "sync")
          WorkflowLabel(workflowID: UUID(3), label: "ios")

          Workflow(
            id: UUID(4),
            number: 4,
            emoji: "🐢",
            title: "Move CI to self-hosted runners",
            repoID: UUID(4),
            status: .needsYou(.fault),
            phase: .execute,
            nowLine: "Tooling fault: gh is not authenticated in the Harness Host. Fix it, then Retry.",
            issueProgress: Workflow.IssueProgress(completed: 2, total: 5),
            linesChanged: Workflow.LinesChanged(added: 88, removed: 12),
            spend: 1.95,
            turns: 69,
            host: "Docker",
            agentSeconds: 38 * 60,
            updatedAt: now.addingTimeInterval(-12 * minute)
          )

          Workflow(
            id: UUID(5),
            number: 5,
            emoji: "🦋",
            title: "Phase sidebar redesign",
            repoID: UUID(1),
            kind: .prototype,
            status: .needsYou(.readyToTry),
            phase: .try,
            nowLine: "Ready to try: branch hercules/phase-sidebar built on the laptop",
            issueProgress: Workflow.IssueProgress(completed: 5, total: 5),
            linesChanged: Workflow.LinesChanged(added: 530, removed: 210),
            spend: 4.20,
            turns: 72,
            host: "Laptop",
            agentSeconds: 82 * 60,
            updatedAt: now.addingTimeInterval(-25 * minute)
          )
          WorkflowLabel(workflowID: UUID(5), label: "ui")

          Workflow(
            id: UUID(6),
            number: 6,
            emoji: "🐝",
            title: "Rate-limit dashboard API",
            repoID: UUID(2),
            kind: .feature,
            status: .running,
            phase: .execute,
            nowLine: "Executing issue 4 of 7: token bucket middleware",
            issueProgress: Workflow.IssueProgress(completed: 3, total: 7),
            linesChanged: Workflow.LinesChanged(added: 302, removed: 18),
            spend: 5.60,
            turns: 93,
            host: "Sprite",
            agentSeconds: 70 * 60,
            updatedAt: now.addingTimeInterval(-2 * minute)
          )
          WorkflowLabel(workflowID: UUID(6), label: "security")

          Workflow(
            id: UUID(7),
            number: 7,
            emoji: "🌵",
            title: "Harness Host reconnect on sleep",
            repoID: UUID(1),
            kind: .feature,
            status: .running,
            phase: .review,
            nowLine: "Review: 3 personas reading the diff (security, API, tests)",
            issueProgress: Workflow.IssueProgress(completed: 8, total: 8),
            linesChanged: Workflow.LinesChanged(added: 744, removed: 121),
            spend: 9.30,
            turns: 105,
            host: "Sprite",
            agentSeconds: 160 * 60,
            updatedAt: now.addingTimeInterval(-6 * minute)
          )
          WorkflowLabel(workflowID: UUID(7), label: "agent")
          WorkflowLabel(workflowID: UUID(7), label: "reliability")

          Workflow(
            id: UUID(8),
            number: 8,
            emoji: "🍄",
            title: "Why does cold start take 9s?",
            repoID: UUID(3),
            kind: .investigation,
            status: .running,
            phase: .design,
            nowLine: "Designing: agent is profiling launch with Instruments traces",
            spend: 0.85,
            turns: 7,
            host: "Laptop",
            updatedAt: now.addingTimeInterval(-1 * minute)
          )
          WorkflowLabel(workflowID: UUID(8), label: "perf")
          WorkflowLabel(workflowID: UUID(8), label: "ios")

          Workflow(
            id: UUID(9),
            number: 9,
            emoji: "🌻",
            title: "Docs search with typo tolerance",
            repoID: UUID(5),
            kind: .feature,
            status: .running,
            phase: .allocate,
            nowLine: "Allocating: carving the PRD into issues",
            spend: 0.60,
            turns: 45,
            host: "Docker",
            agentSeconds: 6 * 60,
            updatedAt: now.addingTimeInterval(-4 * minute)
          )
          WorkflowLabel(workflowID: UUID(9), label: "search")

          Workflow(
            id: UUID(10),
            number: 10,
            emoji: "🍋",
            title: "Pin ACP schema 0.9",
            repoID: UUID(1),
            kind: .bug,
            status: .running,
            phase: .execute,
            nowLine: "Executing issue 2 of 3: regenerate Swift types",
            issueProgress: Workflow.IssueProgress(completed: 1, total: 3),
            linesChanged: Workflow.LinesChanged(added: 1204, removed: 1180),
            spend: 1.15,
            turns: 69,
            host: "Laptop",
            agentSeconds: 21 * 60,
            updatedAt: now.addingTimeInterval(-3 * minute)
          )
          WorkflowLabel(workflowID: UUID(10), label: "agent")

          Workflow(
            id: UUID(11),
            number: 11,
            emoji: "🚀",
            title: "Invoice PDF layout",
            repoID: UUID(2),
            kind: .feature,
            status: .inReview,
            phase: .pr,
            nowLine: "PR #418 open, checks passed, 1 approval",
            issueProgress: Workflow.IssueProgress(completed: 4, total: 4),
            linesChanged: Workflow.LinesChanged(added: 260, removed: 74),
            spend: 3.90,
            turns: 81,
            host: "Sprite",
            agentSeconds: 58 * 60,
            pullRequest: Workflow.PullRequest(number: 418, checks: .passed),
            updatedAt: now.addingTimeInterval(-70 * minute)
          )
          WorkflowLabel(workflowID: UUID(11), label: "billing")

          Workflow(
            id: UUID(12),
            number: 12,
            emoji: "⛵",
            title: "Dark mode tokens",
            repoID: UUID(5),
            kind: .feature,
            status: .inReview,
            phase: .pr,
            nowLine: "PR #96: 1 check failing (visual diff), 2 review comments",
            issueProgress: Workflow.IssueProgress(completed: 3, total: 3),
            linesChanged: Workflow.LinesChanged(added: 190, removed: 88),
            spend: 2.25,
            turns: 75,
            host: "Docker",
            agentSeconds: 44 * 60,
            pullRequest: Workflow.PullRequest(number: 96, checks: .failing),
            updatedAt: now.addingTimeInterval(-140 * minute)
          )
          WorkflowLabel(workflowID: UUID(12), label: "ui")

          Workflow(
            id: UUID(13),
            number: 13,
            emoji: "🎈",
            title: "Terraform state locking",
            repoID: UUID(4),
            kind: .bug,
            status: .inReview,
            phase: .pr,
            nowLine: "PR #57: checks running, no reviewer yet",
            issueProgress: Workflow.IssueProgress(completed: 2, total: 2),
            linesChanged: Workflow.LinesChanged(added: 42, removed: 9),
            spend: 0.95,
            turns: 69,
            host: "Laptop",
            agentSeconds: 19 * 60,
            pullRequest: Workflow.PullRequest(number: 57, checks: .running),
            updatedAt: now.addingTimeInterval(-15 * minute)
          )
          WorkflowLabel(workflowID: UUID(13), label: "ci")

          Workflow(
            id: UUID(14),
            number: 14,
            emoji: "🔭",
            title: "Grok agent profile",
            repoID: UUID(1),
            kind: .feature,
            status: .done,
            phase: .pr,
            nowLine: "Merged as PR #273",
            issueProgress: Workflow.IssueProgress(completed: 5, total: 5),
            linesChanged: Workflow.LinesChanged(added: 388, removed: 22),
            spend: 6.40,
            turns: 99,
            host: "Laptop",
            agentSeconds: 108 * 60,
            updatedAt: now.addingTimeInterval(-26 * hour)
          )
          WorkflowLabel(workflowID: UUID(14), label: "agent")

          Workflow(
            id: UUID(15),
            number: 15,
            emoji: "🧭",
            title: "Webhook signature check",
            repoID: UUID(2),
            kind: .bug,
            status: .done,
            phase: .pr,
            nowLine: "Merged as PR #411",
            issueProgress: Workflow.IssueProgress(completed: 3, total: 3),
            linesChanged: Workflow.LinesChanged(added: 96, removed: 14),
            spend: 2.10,
            turns: 84,
            host: "Sprite",
            agentSeconds: 35 * 60,
            updatedAt: now.addingTimeInterval(-50 * hour)
          )
          WorkflowLabel(workflowID: UUID(15), label: "security")
          WorkflowLabel(workflowID: UUID(15), label: "p1")

          Workflow(
            id: UUID(16),
            number: 16,
            emoji: "🪁",
            title: "Map clustering spike",
            repoID: UUID(3),
            kind: .prototype,
            status: .done,
            phase: .pr,
            nowLine: "Shipped and followed up: new Design opened for zoom levels",
            issueProgress: Workflow.IssueProgress(completed: 2, total: 2),
            linesChanged: Workflow.LinesChanged(added: 154, removed: 3),
            spend: 1.40,
            turns: 78,
            host: "Laptop",
            agentSeconds: 27 * 60,
            updatedAt: now.addingTimeInterval(-96 * hour)
          )
          WorkflowLabel(workflowID: UUID(16), label: "ios")

          Workflow(
            id: UUID(17),
            number: 17,
            emoji: "🎲",
            title: "Stale worktree warning",
            repoID: UUID(1),
            kind: .feature,
            status: .done,
            phase: .pr,
            nowLine: "Merged as PR #270",
            issueProgress: Workflow.IssueProgress(completed: 2, total: 2),
            linesChanged: Workflow.LinesChanged(added: 120, removed: 8),
            spend: 1.05,
            turns: 81,
            host: "Laptop",
            agentSeconds: 22 * 60,
            updatedAt: now.addingTimeInterval(-140 * hour)
          )
          WorkflowLabel(workflowID: UUID(17), label: "ui")

          Workflow(
            id: UUID(18),
            number: 18,
            emoji: "🧩",
            title: "Multi-currency ledger",
            repoID: UUID(2),
            kind: .feature,
            status: .parked,
            phase: .design,
            nowLine: "Snoozed until Jan 6, waiting on finance sign-off",
            spend: 3.10,
            turns: 24,
            host: "Laptop",
            updatedAt: now.addingTimeInterval(-72 * hour)
          )
          WorkflowLabel(workflowID: UUID(18), label: "billing")

          Workflow(
            id: UUID(19),
            number: 19,
            emoji: "🪴",
            title: "Swap Redis for Valkey",
            repoID: UUID(4),
            kind: .investigation,
            status: .parked,
            phase: .execute,
            nowLine: "Abandoned after try-out; branch kept for reference",
            issueProgress: Workflow.IssueProgress(completed: 3, total: 6),
            linesChanged: Workflow.LinesChanged(added: 210, removed: 190),
            spend: 4.75,
            turns: 123,
            host: "Docker",
            agentSeconds: 90 * 60,
            updatedAt: now.addingTimeInterval(-200 * hour)
          )
          WorkflowLabel(workflowID: UUID(19), label: "perf")

          Workflow(
            id: UUID(20),
            number: 20,
            emoji: "🐳",
            title: "Hand-off checklist in Design window",
            repoID: UUID(1),
            kind: .prototype,
            status: .parked,
            phase: .design,
            nowLine: "Set aside: overlaps with the Brief work",
            spend: 0.40,
            turns: 5,
            host: "Laptop",
            updatedAt: now.addingTimeInterval(-30 * hour)
          )
          WorkflowLabel(workflowID: UUID(20), label: "ui")
        }
      }
    }
  }

  private let minute: TimeInterval = 60
  private let hour: TimeInterval = 60 * minute
#endif
