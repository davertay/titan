import ACP
import Foundation
import Store

#if DEBUG

extension PreviewData {
    static let shared = PreviewData()
    static let sharedActive = PreviewData(isFinished: false)

    var replied: TranscriptTurn { turn(repliedRow) }
    var explored: TranscriptTurn { turn(exploredRow) }
    var ran: TranscriptTurn { turn(ranRow) }
    var failed: TranscriptTurn { turn(failedRow) }
    var host: TranscriptTurn { turn(hostRow) }
    var working: TranscriptTurn { turn(workingRow) }
    var brokeMidTool: TranscriptTurn { turn(brokeMidToolRow) }
    var herculesTools: TranscriptTurn { turn(herculesToolsRow) }
    var asked: TranscriptTurn { turn(askedRow) }
    var asking: TranscriptTurn { turn(askingRow) }
    var dismissed: TranscriptTurn { turn(dismissedRow) }
    var interviewed: TranscriptTurn { turn(interviewedRow) }
    var askedFirst: TranscriptTurn { turn(askedFirstRow) }
    /// Turns whose work splits at their answered questions.
    var splitAtQuestions: [TranscriptTurn] { [interviewed, askedFirst] }
}

struct PreviewData {
    private let sessionID = UUID()
    private let now = Date()

    private let isFinished: Bool

    init(isFinished: Bool = true) {
        self.isFinished = isFinished
    }

    private let repliedUUID = UUID()
    private var repliedRow: TurnRow {
        TurnRow(
            id: repliedUUID, sessionID: sessionID,
            userPrompt: "Add a **retry** button to the failure callout, and keep the message short.",
            durationMs: duration(4_200), costAmount: 0.04, costCurrency: "USD", createdAt: now, updatedAt: now
        )
    }

    private let exploredUUID = UUID()
    private var exploredRow: TurnRow {
        TurnRow(
            id: exploredUUID, sessionID: sessionID,
            userPrompt: "How does the design phase hand its summary to Allocate today?",
            durationMs: duration(18_400), costAmount: 0.19, costCurrency: "USD",
            createdAt: now.addingTimeInterval(1), updatedAt: now
        )
    }

    private let ranUUID = UUID()
    private var ranRow: TurnRow {
        TurnRow(
            id: ranUUID, sessionID: sessionID,
            userPrompt: "Check the Store tests still pass, then clean up the stale worktrees.",
            durationMs: duration(31_700), costAmount: 0.31, costCurrency: "USD",
            createdAt: now.addingTimeInterval(2), updatedAt: now
        )
    }

    private let failedUUID = UUID()
    private var failedRow: TurnRow {
        TurnRow(
            id: failedUUID, sessionID: sessionID, userPrompt: "Now run the tests.",
            isError: true, durationMs: duration(900), createdAt: now.addingTimeInterval(3), updatedAt: now
        )
    }

    private let hostUUID = UUID()
    private var hostRow: TurnRow {
        TurnRow(
            id: hostUUID, sessionID: sessionID,
            userPrompt: "Produce the complete design summary now and save it by calling the write_artifact tool.",
            durationMs: duration(2_000), origin: TurnOrigin.hostRawValue, hostLabel: "Generate Design Summary",
            createdAt: now.addingTimeInterval(4), updatedAt: now
        )
    }

    /// A reply followed by tool calls, the last still running while the Turn is.
    private let workingUUID = UUID()
    private var workingRow: TurnRow {
        TurnRow(
            id: workingUUID, sessionID: sessionID, userPrompt: "Fold each Turn's work behind its footer.",
            durationMs: duration(12_600), costAmount: 0.12, costCurrency: "USD",
            createdAt: now.addingTimeInterval(5), updatedAt: now
        )
    }

    /// A reply, then a tool call that failed as the Turn errored.
    private let brokeMidToolUUID = UUID()
    private var brokeMidToolRow: TurnRow {
        TurnRow(
            id: brokeMidToolUUID, sessionID: sessionID, userPrompt: "Run the Chat tests again.",
            isError: true, durationMs: duration(6_300), createdAt: now.addingTimeInterval(6), updatedAt: now
        )
    }

    /// A call to each Hercules tool, the Issue tools in each status.
    private let herculesToolsUUID = UUID()
    private var herculesToolsRow: TurnRow {
        TurnRow(
            id: herculesToolsUUID, sessionID: sessionID, userPrompt: "Carve the design into Issues and review them.",
            durationMs: duration(24_800), costAmount: 0.27, costCurrency: "USD",
            createdAt: now.addingTimeInterval(7), updatedAt: now
        )
    }

    /// Answered `ask_user` calls: one question, several in one call, and a note-only answer.
    private let askedUUID = UUID()
    private var askedRow: TurnRow {
        TurnRow(
            id: askedUUID, sessionID: sessionID, userPrompt: "Grill me on the offline notes design.",
            durationMs: duration(96_000), costAmount: 0.22, costCurrency: "USD",
            createdAt: now.addingTimeInterval(8), updatedAt: now
        )
    }

    /// A question still waiting on its answer.
    private let askingUUID = UUID()
    private var askingRow: TurnRow {
        TurnRow(
            id: askingUUID, sessionID: sessionID, userPrompt: "Plan the sync layer.",
            durationMs: duration(41_000), costAmount: 0.08, costCurrency: "USD",
            createdAt: now.addingTimeInterval(9), updatedAt: now
        )
    }

    /// A question the user dismissed, which stopped the Turn.
    private let dismissedUUID = UUID()
    private var dismissedRow: TurnRow {
        TurnRow(
            id: dismissedUUID, sessionID: sessionID, userPrompt: "Pick a conflict strategy with me.",
            isError: true, durationMs: duration(15_000), createdAt: now.addingTimeInterval(10), updatedAt: now
        )
    }

    /// Work split at answered questions: some work, two questions back to back, more work, a third
    /// question, then the work and reply after it.
    private let interviewedUUID = UUID()
    private var interviewedRow: TurnRow {
        TurnRow(
            id: interviewedUUID, sessionID: sessionID, userPrompt: "Design offline notes with me.",
            durationMs: duration(184_000), costAmount: 0.41, costCurrency: "USD",
            createdAt: now.addingTimeInterval(11), updatedAt: now
        )
    }

    /// A question asked before any work, then work with no reply after it yet.
    private let askedFirstUUID = UUID()
    private var askedFirstRow: TurnRow {
        TurnRow(
            id: askedFirstUUID, sessionID: sessionID, userPrompt: "Add a sync status badge.",
            durationMs: duration(52_000), costAmount: 0.09, costCurrency: "USD",
            createdAt: now.addingTimeInterval(12), updatedAt: now
        )
    }

    private var messageRuns: [MessageRunRow] {
        [
            run(repliedRow, 0, .message, "Done. `FailureCallout` now takes an optional `retry` action:\n\n- shown only when one is passed\n- labelled **Retry**"),
            run(exploredRow, 0, .thought, "Start from the PRD, then find where the artifact is written and who reads it."),
            run(exploredRow, 7, .message, "The summary is a file, not a message: the host Turn asks the agent to call `write_artifact`, the Store records its path on the Turn, and Allocate opens it from there.\n\n- **Writer:** `DesignModel.generateSummary()`\n- **Reader:** `AllocateModel.loadDesign()`"),
            run(ranRow, 6, .message, "All **42** Store tests pass. I didn't remove the worktrees — the force delete was denied."),
            run(workingRow, 0, .message, "I'll read the current layout first, then replace `rows(in:)`."),
            run(workingRow, 3, .message, "The layout model is in. Now the view and its previews."),
            run(brokeMidToolRow, 0, .message, "Running the Chat tests now."),
            run(askedRow, 0, .message, "A few decisions before I write the design up."),
            run(askedRow, 4, .message, "Settled: SQLite storage, both conflict strategies behind a setting, and no attachments yet."),
            run(askingRow, 0, .message, "One question first."),
            run(interviewedRow, 0, .thought, "Read the PRD and the current note store before asking anything."),
            run(interviewedRow, 3, .message, "Two decisions before I go further."),
            run(interviewedRow, 8, .message, "One more, then I'll write it up."),
            run(interviewedRow, 12, .message, "The design is written: SQLite storage, both conflict strategies behind a setting, and room in the schema for attachments later."),
        ]
    }

    private var toolCalls: [ToolCallRow] {
        [
            call(exploredRow, 1, "Read docs/prd/workflow-design-phase.md", kind: .read),
            call(exploredRow, 2, "grep \"artifactPath\" lib/Sources", kind: .search),
            call(exploredRow, 3, "mcp__hercules__read_artifact", kind: nil),
            call(exploredRow, 4, "Plan the trace from writer to reader", kind: .think),
            call(exploredRow, 5, "Fetch https://agentclientprotocol.com/protocol/tool-calls", kind: .fetch),
            call(exploredRow, 6, "TodoWrite", kind: .other),
            call(
                ranRow, 0, "Run Store tests", kind: .execute,
                rawInput: #"{"command":"swift test --package-path lib --filter StoreTests"}"#, permission: .allowed
            ),
            call(
                ranRow, 1, "Remove stale worktrees", kind: .execute,
                rawInput: #"{"command":"rm -rf ~/.hercules/workflows/*/worktree"}"#, permission: .refused
            ),
            call(ranRow, 2, "Edit lib/Tests/StoreTests/WorktreeTests.swift", kind: .edit),
            call(ranRow, 3, "Move notes/worktrees.md to docs/worktrees.md", kind: .move),
            call(ranRow, 4, "Delete lib/Tests/StoreTests/Fixtures/stale.sqlite", kind: .delete),
            call(ranRow, 5, "Switch mode to plan", kind: .switchMode),
            call(workingRow, 1, "Read lib/Sources/Chat/TranscriptLayout.swift", kind: .read),
            call(workingRow, 2, "Edit lib/Sources/Chat/TranscriptLayout.swift", kind: .edit),
            call(workingRow, 4, "Edit lib/Sources/Chat/TranscriptTurnRows.swift", kind: .edit),
            call(
                workingRow, 5, "Build Chat", kind: .execute,
                rawInput: #"{"command":"swift build -c release --target Chat"}"#,
                status: isFinished ? .completed : .inProgress
            ),
            call(
                brokeMidToolRow, 1, "Run Chat tests", kind: .execute,
                rawInput: #"{"command":"swift test --package-path lib --filter TranscriptLayoutTests"}"#,
                status: .failed
            ),
            call(
                herculesToolsRow, 0, "mcp__hercules__load_skill", kind: nil,
                output: "# implement-issue\n\nYou are an Execute Phase agent for a Hercules Workflow."
            ),
            call(
                herculesToolsRow, 1, "mcp__hercules__create_issue", kind: nil,
                rawInput: ###"{"number":3,"title":"Split the fold at each question","body":"## What to build","dependencies":[1]}"###,
                output: "Created Issue #3."
            ),
            call(
                herculesToolsRow, 2, "mcp__hercules__create_issue", kind: nil,
                rawInput: ###"{"number":4,"title":"Q&A row for answered questions","body":"## What to build\n…"}"###,
                status: .inProgress
            ),
            call(
                herculesToolsRow, 3, "mcp__hercules__create_issue", kind: nil,
                rawInput: #"{"number":3,"title":"Duplicate of the fold split","body":"…"}"#,
                output: "create_issue failed: Issue #3 already exists.", status: .failed
            ),
            call(
                herculesToolsRow, 4, "mcp__hercules__propose_issue", kind: nil,
                rawInput: #"{"title":"Truncate long Issue titles in the DAG","body":"…"}"#,
                output: HerculesMCP.proposedIssueText(number: 12)
            ),
            call(
                herculesToolsRow, 5, "mcp__hercules__propose_issue", kind: nil,
                rawInput: #"{"title":"Cover the heading fallback","body":"…"}"#, status: .pending
            ),
            call(
                herculesToolsRow, 6, "mcp__hercules__propose_issue", kind: nil,
                rawInput: #"{"title":"Tidy the preview fixtures","body":"…"}"#,
                output: "propose_issue failed: the database is locked.", status: .failed
            ),
            call(
                herculesToolsRow, 7, "mcp__hercules__submit_review", kind: nil,
                rawInput: ###"{"summary":"## Standards review\n\nNo findings; the decoders match the style."}"###,
                output: "Submitted your review Summary."
            ),
            call(
                herculesToolsRow, 8, "mcp__hercules__write_artifact", kind: nil,
                rawInput: ###"{"markdown":"# Design Summary: Hercules tool rows\n\n## Context\n…"}"###,
                output: "Wrote artifact to /tmp/design/summary.md."
            ),
            call(
                askedRow, 1, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Storage","question":"How should offline notes be stored?","multiSelect":false,"options":[{"label":"Use SQLite","description":"A real database, migrations and all"},{"label":"Use a flat file","description":"One JSON blob, rewritten on save"}]}]}"#,
                output: #"{"answers":[{"header":"Storage","selected":["Use SQLite"]}]}"#
            ),
            call(
                askedRow, 2, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Sync","question":"What should happen to edits made while offline?","multiSelect":true,"options":[{"label":"Last write wins","description":"Simplest, loses concurrent edits"},{"label":"Keep both","description":"Fork the note and let the user merge"},{"label":"Ask each time","description":"Prompt on every conflict"}]},{"header":"Scope","question":"Should the first cut sync deletions too?","multiSelect":false,"options":[{"label":"Yes","description":"Tombstones from day one"},{"label":"No","description":"Deletions stay local for now"}]}]}"#,
                output: #"{"answers":[{"header":"Sync","note":"behind a setting, last write wins by default","selected":["Last write wins","Keep both"]},{"header":"Scope","selected":["Yes"]}]}"#
            ),
            call(
                askedRow, 3, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Attachments","question":"Do notes need attachments in this version?","multiSelect":false,"options":[{"label":"Yes","description":"Images and PDFs"},{"label":"No","description":"Text only"}]}]}"#,
                output: #"{"answers":[{"header":"Attachments","note":"Not yet. Leave room in the schema for them later.","selected":[]}]}"#
            ),
            call(
                askingRow, 1, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Transport","question":"How should the sync layer talk to the server?","options":[{"label":"WebSocket","description":"Push both ways"},{"label":"Polling","description":"Every 30 seconds"}]},{"header":"Retry","question":"How long should a failed sync keep retrying?"}]}"#,
                status: .inProgress
            ),
            call(
                dismissedRow, 0, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Conflicts","question":"Which conflict strategy should we start with?","options":[{"label":"Last write wins","description":"Simplest"},{"label":"Keep both","description":"Fork and merge"}]}]}"#,
                output: "```\nask_user cancelled: the user dismissed the question without answering. Do not assume an answer; stop and wait for the next instruction.\n```",
                status: .failed
            ),
            call(interviewedRow, 1, "Read docs/prd/offline-notes.md", kind: .read),
            call(interviewedRow, 2, "grep \"NoteStore\" lib/Sources", kind: .search),
            call(
                interviewedRow, 4, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Storage","question":"How should offline notes be stored?","multiSelect":false,"options":[{"label":"Use SQLite","description":"A real database, migrations and all"},{"label":"Use a flat file","description":"One JSON blob, rewritten on save"}]}]}"#,
                output: #"{"answers":[{"header":"Storage","selected":["Use SQLite"]}]}"#
            ),
            call(
                interviewedRow, 5, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Sync","question":"What should happen to edits made while offline?","multiSelect":true,"options":[{"label":"Last write wins","description":"Simplest, loses concurrent edits"},{"label":"Keep both","description":"Fork the note and let the user merge"}]}]}"#,
                output: #"{"answers":[{"header":"Sync","note":"behind a setting, last write wins by default","selected":["Last write wins","Keep both"]}]}"#
            ),
            call(interviewedRow, 6, "Read lib/Sources/Notes/SyncEngine.swift", kind: .read),
            call(interviewedRow, 7, "Plan the conflict setting", kind: .think),
            call(
                interviewedRow, 9, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Attachments","question":"Do notes need attachments in this version?","multiSelect":false,"options":[{"label":"Yes","description":"Images and PDFs"},{"label":"No","description":"Text only"}]}]}"#,
                output: #"{"answers":[{"header":"Attachments","note":"Not yet. Leave room in the schema for them later.","selected":[]}]}"#
            ),
            call(interviewedRow, 10, "Read lib/Sources/Notes/Schema.swift", kind: .read),
            call(
                interviewedRow, 11, "mcp__hercules__write_artifact", kind: nil,
                rawInput: ###"{"markdown":"# Design Summary: Offline notes\n\n## Context\n…"}"###,
                output: "Wrote artifact to /tmp/design/summary.md."
            ),
            call(
                askedFirstRow, 0, "mcp__hercules__ask_user", kind: nil,
                rawInput: #"{"questions":[{"header":"Placement","question":"Where should the badge sit?","multiSelect":false,"options":[{"label":"Toolbar","description":"Always visible"},{"label":"Sidebar footer","description":"Out of the way"}]}]}"#,
                output: #"{"answers":[{"header":"Placement","selected":["Toolbar"]}]}"#
            ),
            call(askedFirstRow, 1, "Read lib/Sources/Notes/NotesToolbar.swift", kind: .read),
            call(
                askedFirstRow, 2, "Edit lib/Sources/Notes/NotesToolbar.swift", kind: .edit,
                status: isFinished ? .completed : .inProgress
            ),
        ]
    }

    /// The Hercules tool calls in ``herculesTools``, in position order.
    var herculesToolCalls: [TranscriptToolCall] {
        herculesTools.entries.compactMap { entry in
            guard case let .toolCall(call) = entry else { return nil }
            return call
        }
    }

    /// The answered calls in ``asked``, each as its questions and answers, in position order.
    var answeredQuestions: [[AnsweredQuestion]] {
        asked.entries.compactMap { entry in
            guard case let .toolCall(call) = entry else { return nil }
            return call.answeredQuestions
        }
    }

    var turns: [TranscriptTurn] {
        transcriptTurns(
            turns: [
                repliedRow, exploredRow, ranRow, failedRow, hostRow, workingRow, brokeMidToolRow, herculesToolsRow,
                askedRow, askingRow, dismissedRow, interviewedRow, askedFirstRow,
            ],
            messageRuns: messageRuns, toolCalls: toolCalls
        )
    }

    func toolCall(_ kind: ToolKind?) -> TranscriptToolCall {
        var found: TranscriptToolCall?
        for turn in turns {
            for entry in turn.entries {
                if case let .toolCall(toolCall) = entry, toolCall.kind == kind {
                    found = toolCall
                    break
                }
            }
            if found != nil { break }
        }
        guard let found else {
            assertionFailure("Tool call turn not found in PreviewData")
        }
        return found
    }

    private func turn(_ turnRow: TurnRow) -> TranscriptTurn {
        guard let foundTurn = turns.first(where: { $0.id == turnRow.id }) else {
            assertionFailure("Turn not found in PreviewData")
        }
        return foundTurn
    }

    private func run(_ turn: TurnRow, _ position: Int, _ kind: MessageRunKind, _ text: String) -> MessageRunRow {
        MessageRunRow(
            id: UUID(), turnID: turn.id, position: position, kind: kind.rawValue, text: text,
            createdAt: now, updatedAt: now
        )
    }

    private func call(
        _ turn: TurnRow, _ position: Int, _ title: String, kind: ToolKind?, rawInput: String? = nil,
        output: String? = nil, permission: ToolCallPermission? = nil, status: ToolCallStatus = .completed
    ) -> ToolCallRow {
        ToolCallRow(
            id: UUID(), turnID: turn.id, position: position, toolCallID: "toolu_\(position)", title: title,
            kind: kind?.rawValue, status: status.rawValue, content: output.map(content(text:)) ?? "[]",
            rawInput: rawInput, permission: permission?.rawValue, createdAt: now, updatedAt: now
        )
    }

    /// `text` as the JSON of a call's ACP content: one text block.
    private func content(text: String) -> String {
        let block: [String: Any] = ["type": "content", "content": ["type": "text", "text": text]]
        let data = try! JSONSerialization.data(withJSONObject: [block])
        return String(decoding: data, as: UTF8.self)
    }

    private func duration(_ duration: Int) -> Int? {
        isFinished ? duration : nil
    }
}

#endif
