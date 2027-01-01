import DAGGraphUI
import Dependencies
import Foundation
import Store
import Testing

@testable import Chat

private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

/// The per-Turn activity footer's derivation: the `NodeActivity` each Turn builds from its own rows, and
/// the live state its trailing icon shows. Pure functions over in-memory rows, no database.
@Suite("Turn activity")
struct TurnActivityTests {

    // MARK: - NodeActivity

    @Test("A running Turn's elapsed ticks from its start, and its cost stays hidden")
    func runningTurnTicksFromStartWithoutCost() throws {
        let turn = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "go",
            costAmount: 0.30, costCurrency: "USD", createdAt: fixedDate, updatedAt: fixedDate
        )
        let runs = [
            Self.run(id: -11, turn: -10, position: 0, kind: .thought, text: "Hmm."),
            Self.run(id: -12, turn: -10, position: 2, kind: .message, text: "Reading."),
        ]
        let calls = [Self.call(id: -13, turn: -10, position: 1, status: "completed")]

        let transcript = try #require(
            transcriptTurns(turns: [turn], messageRuns: runs, toolCalls: calls).first
        )

        #expect(
            transcript.activity(clock: fixedDate.addingTimeInterval(7))
                == NodeActivity(steps: 2, tools: 1, elapsed: .seconds(7), cost: nil, isRunning: true)
        )
        // The footer appears at the Turn's start, reading 0s.
        #expect(transcript.activity(clock: fixedDate).elapsed == .seconds(0))
    }

    @Test("A finished Turn freezes at its duration and shows its own cost, not the Session's")
    func finishedTurnFreezesAndShowsOwnCost() throws {
        let first = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "one", durationMs: 2_000,
            costAmount: 0.10, costCurrency: "USD", createdAt: fixedDate, updatedAt: fixedDate
        )
        let second = TurnRow(
            id: UUID(-20), sessionID: UUID(-2), userPrompt: "two", durationMs: 4_500,
            costAmount: 0.25, costCurrency: "USD", createdAt: fixedDate.addingTimeInterval(10), updatedAt: fixedDate
        )
        let runs = [Self.run(id: -21, turn: -20, position: 0, kind: .message, text: "Done.")]

        let turns = transcriptTurns(turns: [first, second], messageRuns: runs, toolCalls: [])
        let later = fixedDate.addingTimeInterval(600)

        #expect(turns.map { $0.activity(clock: later).elapsed } == [.milliseconds(2_000), .milliseconds(4_500)])
        #expect(turns.map { $0.activity(clock: later).isRunning } == [false, false])
        // The Session's cumulative cost less the Turn before's.
        let costs = turns.map { $0.activity(clock: later).cost }
        #expect(costs[0] == 0.10)
        #expect(abs(try #require(costs[1]) - 0.15) < 1e-9)
        // Counts are the Turn's own.
        #expect(turns.map { $0.activity(clock: later).steps } == [0, 1])
    }

    @Test("A finished Turn that cost nothing, or reported no cost in USD, shows no cost")
    func finishedTurnWithoutPositiveCostHidesIt() {
        let free = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "cached", durationMs: 1_000,
            costAmount: 0, costCurrency: "USD", createdAt: fixedDate, updatedAt: fixedDate
        )
        let euros = TurnRow(
            id: UUID(-20), sessionID: UUID(-3), userPrompt: "elsewhere", durationMs: 1_000,
            costAmount: 0.50, costCurrency: "EUR", createdAt: fixedDate.addingTimeInterval(1), updatedAt: fixedDate
        )

        let turns = transcriptTurns(turns: [free, euros], messageRuns: [], toolCalls: [])

        #expect(turns.map { $0.activity(clock: fixedDate).cost } == [nil, nil])
    }

    @Test("Own cost is reckoned per Session when the conversation spans several")
    func ownCostIsPerSession() {
        let first = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "one", durationMs: 1_000,
            costAmount: 0.40, costCurrency: "USD", createdAt: fixedDate, updatedAt: fixedDate
        )
        let other = TurnRow(
            id: UUID(-20), sessionID: UUID(-3), userPrompt: "two", durationMs: 1_000,
            costAmount: 0.50, costCurrency: "USD", createdAt: fixedDate.addingTimeInterval(1), updatedAt: fixedDate
        )

        let turns = transcriptTurns(turns: [first, other], messageRuns: [], toolCalls: [])

        // The second Session's first Turn owns its whole cumulative cost.
        #expect(turns.map(\.ownCostUSD) == [0.40, 0.50])
    }

    // MARK: - Live state

    @Test("An unfinished Turn ending in a thought run is thinking")
    func thoughtLastIsThinking() throws {
        let turn = Self.unfinishedTurn
        let runs = [
            Self.run(id: -11, turn: -10, position: 0, kind: .message, text: "Let me look."),
            Self.run(id: -12, turn: -10, position: 2, kind: .thought, text: "The test mocks the clock…"),
        ]
        let calls = [Self.call(id: -13, turn: -10, position: 1, status: "completed")]

        let transcript = try #require(transcriptTurns(turns: [turn], messageRuns: runs, toolCalls: calls).first)

        #expect(transcript.liveState == .thinking)
    }

    @Test("An unfinished Turn ending in an unfinished tool call is using a tool", arguments: ["pending", "in_progress"])
    func unfinishedToolCallLastIsUsingTool(status: String) throws {
        let runs = [Self.run(id: -11, turn: -10, position: 0, kind: .thought, text: "Run the tests.")]
        let calls = [Self.call(id: -12, turn: -10, position: 1, status: status)]

        let transcript = try #require(
            transcriptTurns(turns: [Self.unfinishedTurn], messageRuns: runs, toolCalls: calls).first
        )

        #expect(transcript.liveState == .usingTool)
    }

    @Test("An unfinished Turn ending in a reply or a settled tool call shows nothing")
    func otherLastEntriesShowNothing() throws {
        let replied = [Self.run(id: -11, turn: -10, position: 0, kind: .message, text: "Done.")]
        let settled = [
            Self.call(id: -12, turn: -10, position: 0, status: "completed"),
            Self.call(id: -13, turn: -10, position: 1, status: "failed"),
        ]

        #expect(transcriptTurns(turns: [Self.unfinishedTurn], messageRuns: replied, toolCalls: []).first?.liveState == nil)
        #expect(transcriptTurns(turns: [Self.unfinishedTurn], messageRuns: [], toolCalls: settled).first?.liveState == nil)
        // A Turn with no rows yet: the ticking footer alone signals activity.
        #expect(transcriptTurns(turns: [Self.unfinishedTurn], messageRuns: [], toolCalls: []).first?.liveState == nil)
    }

    @Test("A finished Turn shows nothing, whatever its last entry")
    func finishedTurnShowsNothing() throws {
        let turn = TurnRow(
            id: UUID(-10), sessionID: UUID(-2), userPrompt: "go", isError: true, durationMs: 3_000,
            createdAt: fixedDate, updatedAt: fixedDate
        )
        let runs = [Self.run(id: -11, turn: -10, position: 0, kind: .thought, text: "Hmm.")]
        let calls = [Self.call(id: -12, turn: -10, position: 1, status: "in_progress")]

        #expect(transcriptTurns(turns: [turn], messageRuns: runs, toolCalls: []).first?.liveState == nil)
        #expect(transcriptTurns(turns: [turn], messageRuns: [], toolCalls: calls).first?.liveState == nil)
    }

    // MARK: - Fixtures

    private static let unfinishedTurn = TurnRow(
        id: UUID(-10), sessionID: UUID(-2), userPrompt: "go", createdAt: fixedDate, updatedAt: fixedDate
    )

    private static func run(id: Int, turn: Int, position: Int, kind: MessageRunKind, text: String) -> MessageRunRow {
        MessageRunRow(
            id: UUID(id), turnID: UUID(turn), position: position, kind: kind.rawValue, text: text,
            createdAt: fixedDate, updatedAt: fixedDate
        )
    }

    private static func call(id: Int, turn: Int, position: Int, status: String) -> ToolCallRow {
        ToolCallRow(
            id: UUID(id), turnID: UUID(turn), position: position, toolCallID: "call-\(-id)", title: "Bash",
            kind: "execute", status: status, content: "[]", locations: "[]", createdAt: fixedDate,
            updatedAt: fixedDate
        )
    }
}
