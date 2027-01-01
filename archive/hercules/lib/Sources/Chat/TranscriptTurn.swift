import ACP
import Agent
import DAGGraphUI
import Foundation
import Store

/// One Turn of a conversation: its prompt, then what the agent did in it — reply runs, thought runs and
/// tool calls, in `position` order. Built from projected `TurnRow`/`MessageRunRow`/`ToolCallRow` data and
/// consumed by both the live chat and the read-only transcript view, so the two render from one source
/// of truth.
public struct TranscriptTurn: Identifiable, Equatable, Sendable {
    /// The Turn's own row — its timing, cost and outcome.
    public let row: TurnRow
    /// The Turn's reply runs, thought runs and tool calls, ordered by `position`. Empty runs are dropped.
    public let entries: [TranscriptEntry]
    /// What the Turn cost in USD on its own (see `ownCostsUSD`); `nil` when the agent reported no cost in
    /// USD.
    public let ownCostUSD: Double?

    init(row: TurnRow, entries: [TranscriptEntry], ownCostUSD: Double? = nil) {
        self.row = row
        self.entries = entries
        self.ownCostUSD = ownCostUSD
    }

    public var id: UUID { row.id }

    public var prompt: String { row.userPrompt }

    /// What the failure bubble reads on an errored Turn.
    public static let failureText = "Turn failed."

    /// Whether the Turn has finished, read from its row rather than the engine so the read-only viewer
    /// knows too: a Turn's duration is recorded when it ends, errored or not.
    public var isFinished: Bool { row.durationMs != nil }

    /// The Turn's activity footer, in the DAG cards' shared derivation: elapsed ticks from the Turn's
    /// start against `clock` while it runs and freezes at its duration once done; steps are its message
    /// and thought runs, tools its tool calls; cost is its own, shown only once it has finished.
    public func activity(clock: Date) -> NodeActivity {
        let tally = entries.activityTally
        let counts = ActivityCounts(
            tools: tally.tools,
            steps: tally.steps,
            startedAt: row.createdAt,
            durationMs: row.durationMs,
            costUSD: ownCostUSD
        )
        return NodeActivity(counts: counts, running: !isFinished, clock: clock)
    }

    /// What the Turn is doing right now, from its last entry by position: thinking while that is a
    /// thought run, using a tool while it is a tool call not yet completed or failed, otherwise nothing.
    /// Always nothing once the Turn has finished.
    public var liveState: NodeActivity.LiveState? {
        guard !isFinished, let last = entries.last else { return nil }
        switch last {
        case .thought:
            return .thinking
        case .toolCall(let call):
            switch ToolCallStatus(rawValue: call.row.status) {
            case .pending, .inProgress: return .usingTool
            default: return nil
            }
        case .reply:
            return nil
        }
    }
}

/// One position-ordered row of a Turn.
public enum TranscriptEntry: Identifiable, Equatable, Sendable {
    /// A `message` run: the agent's reply text.
    case reply(MessageRunRow)
    /// A `thought` run: the agent's thinking text.
    case thought(MessageRunRow)
    case toolCall(TranscriptToolCall)

    /// The entry's `position`, unique within its Turn.
    public var id: Int {
        switch self {
        case .reply(let run), .thought(let run): run.position
        case .toolCall(let call): call.row.position
        }
    }
}

extension Collection<TranscriptEntry> {
    /// The footer's count vocabulary over these entries: tools are tool calls, steps are message and
    /// thought runs. A Turn's footer and its segments' lines both count with this, so they can't drift.
    var activityTally: (tools: Int, steps: Int) {
        let tools = count { if case .toolCall = $0 { true } else { false } }
        return (tools, count - tools)
    }
}

/// A tool call kept whole: its row (title, kind, status, raw input) together with its decoded text
/// output, rather than split into a call and a separate result.
public struct TranscriptToolCall: Equatable, Sendable {
    public let row: ToolCallRow
    /// The text blocks of the call's content, one per line; empty until it has some. Diffs and
    /// terminals aren't rendered yet.
    public let output: String

    /// The call's ACP kind; `nil` when the agent gave none.
    public var kind: ToolKind? { row.kind.map(ToolKind.init(rawValue:)) }

    /// What the call did, when it is one of Hercules' own tools and can be read.
    var herculesReading: HerculesToolReading? { HerculesToolReading(self) }

    /// What the live Chat's one-line call reads. For a call to a Hercules tool it is its
    /// ``herculesReading``. For an `execute` call it is the command the agent asked to run, read as
    /// ``ToolCallCommand``, the same command its permission request is judged on and what the user needs
    /// to read. For any other kind, or when neither can be read, it is the ACP title.
    public var lineText: String { lineText(reading: herculesReading) }

    /// ``lineText``, given the call's ``herculesReading`` already built.
    func lineText(reading: HerculesToolReading?) -> String {
        if let reading { return reading.text }
        guard kind == .execute,
              let rawInput = row.rawInput,
              let input = try? JSONValue(parsing: Data(rawInput.utf8)),
              let command = ToolCallCommand(rawInput: input)
        else { return row.title }
        return command.description
    }
}

/// Groups the conversation's rows into Turns, oldest first, each Turn's entries ordered by `position`.
/// The single source of truth shared by `ChatEngine` (live chat) and the read-only transcript view, so
/// the two surfaces can't drift apart. Whether a Turn is running is read from its own row (see
/// ``TranscriptTurn/isFinished``), so both surfaces agree on that too.
func transcriptTurns(
    turns: [TurnRow],
    messageRuns: [MessageRunRow],
    toolCalls: [ToolCallRow]
) -> [TranscriptTurn] {
    let sortedTurns = turns.sorted { $0.createdAt < $1.createdAt }
    let runsByTurn = Dictionary(grouping: messageRuns) { $0.turnID }
    let toolCallsByTurn = Dictionary(grouping: toolCalls) { $0.turnID }
    // A conversation can span several Sessions (ADR 0005), and cost is cumulative per Session.
    let costs = Dictionary(grouping: turns, by: \.sessionID).values.reduce(into: [UUID: Double]()) {
        $0.merge(ownCostsUSD(of: $1)) { $1 }
    }

    return sortedTurns.map { turn in
        let entries = (runsByTurn[turn.id] ?? []).compactMap(entry(for:))
            + (toolCallsByTurn[turn.id] ?? []).map { .toolCall(TranscriptToolCall(row: $0, output: outputText(of: $0))) }
        return TranscriptTurn(
            row: turn,
            entries: entries.sorted { $0.id < $1.id },
            ownCostUSD: costs[turn.id]
        )
    }
}

/// `nil` for an empty run or an unrecognised kind.
private func entry(for run: MessageRunRow) -> TranscriptEntry? {
    guard !run.text.isEmpty else { return nil }
    switch run.kindValue {
    case .message: return .reply(run)
    case .thought: return .thought(run)
    case nil: return nil
    }
}

private func outputText(of toolCall: ToolCallRow) -> String {
    let content = (try? JSONDecoder().decode([ToolCallContent].self, from: Data(toolCall.content.utf8))) ?? []
    return content.compactMap { item in
        guard case .content(let content) = item, case .text(let text) = content.content else { return nil }
        return text.text
    }
    .joined(separator: "\n")
}
