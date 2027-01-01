import Foundation
import Store
import Testing

@testable import Chat

/// How a Turn lays out in each ``TranscriptMode``: its prompt, its work, its tail and whether the failure
/// bubble shows.
@MainActor
@Suite("Transcript layout")
struct TranscriptLayoutTests {
    static let now = Date()
    static let turnID = UUID()

    static func turnRow(prompt: String = "go", isError: Bool = false, durationMs: Int? = 1_000) -> TurnRow {
        TurnRow(
            id: turnID, sessionID: UUID(), userPrompt: prompt, isError: isError, durationMs: durationMs,
            createdAt: now, updatedAt: now
        )
    }

    static func run(_ position: Int, _ kind: MessageRunKind, _ text: String) -> MessageRunRow {
        MessageRunRow(
            id: UUID(), turnID: turnID, position: position, kind: kind.rawValue, text: text,
            createdAt: now, updatedAt: now
        )
    }

    static func call(_ position: Int, status: String = "completed", content: String = "[]") -> ToolCallRow {
        ToolCallRow(
            id: UUID(), turnID: turnID, position: position, toolCallID: "call-\(position)", title: "Bash",
            kind: "execute", status: status, content: content, rawInput: #"{"command":"make"}"#,
            createdAt: now, updatedAt: now
        )
    }

    /// An `ask_user` call asking `header`: answered when `status` is completed, still waiting when it is
    /// in progress, and dismissed when it failed.
    static func question(_ position: Int, status: String = "completed", header: String = "Storage") throws
        -> ToolCallRow
    {
        let output = switch status {
        case "completed": #"{"answers":[{"header":"\#(header)","selected":["SQLite"]}]}"#
        case "failed": "ask_user cancelled: the user dismissed the question without answering."
        default: ""
        }
        let block: [String: Any] = ["type": "content", "content": ["type": "text", "text": output]]
        let content = output.isEmpty
            ? "[]" : String(decoding: try JSONSerialization.data(withJSONObject: [block]), as: UTF8.self)
        return ToolCallRow(
            id: UUID(), turnID: turnID, position: position, toolCallID: "call-\(position)",
            title: "mcp__hercules__ask_user", status: status, content: content,
            rawInput: #"{"questions":[{"header":"\#(header)","question":"Where?"}]}"#, createdAt: now,
            updatedAt: now
        )
    }

    static func layout(
        _ turn: TurnRow, runs: [MessageRunRow] = [], calls: [ToolCallRow] = [], in mode: TranscriptMode = .compact
    ) throws -> TranscriptTurnLayout {
        try #require(transcriptTurns(turns: [turn], messageRuns: runs, toolCalls: calls).first).layout(in: mode)
    }

    @Test("A Turn with no tool calls lays out as its prompt card and its reply as the tail, with no work")
    func noToolCallsLayout() throws {
        let reply = Self.run(0, .message, "hello")

        for mode in [TranscriptMode.compact, .detail] {
            let layout = try Self.layout(Self.turnRow(prompt: "hi"), runs: [reply], in: mode)
            #expect(layout == TranscriptTurnLayout(
                prompt: .card("hi"), segments: [TranscriptSegment(work: [], question: nil)], tail: reply,
                showsFailure: false
            ))
            #expect(!layout.hasWork)
        }
    }

    @Test("A finished Turn's latest reply is its tail; the earlier reply and the tool call are its work")
    func finishedTurnTail() throws {
        let interim = Self.run(0, .message, "Building.")
        let final = Self.run(2, .message, "Done.")
        let layout = try Self.layout(Self.turnRow(), runs: [interim, final], calls: [Self.call(1)])

        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 0), .entry(position: 1)]])
        #expect(layout.hasWork)
        #expect(layout.segments.map(\.question) == [nil])
        #expect(layout.tail == final)
        #expect(!layout.showsFailure)
    }

    @Test("While a Turn runs a tool call, its latest reply stays the tail")
    func runningMidToolKeepsTail() throws {
        let reply = Self.run(0, .message, "Building.")
        let layout = try Self.layout(
            Self.turnRow(durationMs: nil), runs: [reply], calls: [Self.call(1, status: "in_progress")]
        )

        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 1)]])
        #expect(layout.hasWork)
        #expect(layout.tail == reply)
        #expect(!layout.showsFailure)
    }

    @Test("A Turn with no reply has no tail")
    func noReplyHasNoTail() throws {
        let layout = try Self.layout(
            Self.turnRow(durationMs: nil), runs: [Self.run(0, .thought, "hmm")], calls: [Self.call(1)]
        )

        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 1)]])
        #expect(layout.tail == nil)
    }

    @Test("A Turn that errored mid-tool keeps its latest reply as a plain tail, the later call in its work, and shows the failure")
    func erroredMidToolLayout() throws {
        let reply = Self.run(0, .message, "Running the tests.")
        let layout = try Self.layout(
            Self.turnRow(isError: true), runs: [reply], calls: [Self.call(1, status: "failed"), Self.call(2)]
        )

        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 1), .entry(position: 2)]])
        #expect(layout.hasWork)
        #expect(layout.tail == reply)
        #expect(layout.showsFailure)
    }

    @Test("A Turn that errored after its final reply still shows the failure under that reply")
    func erroredAfterReplyLayout() throws {
        let reply = Self.run(1, .message, "It broke.")
        let layout = try Self.layout(Self.turnRow(isError: true), runs: [reply], calls: [Self.call(0)])

        // Errors are never recorded as reply text, so a reply doesn't stand in for the failure bubble.
        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 0)]])
        #expect(layout.tail == reply)
        #expect(layout.showsFailure)
        #expect(TranscriptTurn.failureText == "Turn failed.")
    }

    @Test("A Turn that errored without replying lays out as its prompt card and the failure bubble")
    func bareFailureLayout() throws {
        for mode in [TranscriptMode.compact, .detail] {
            let layout = try Self.layout(Self.turnRow(prompt: "hi", isError: true), in: mode)
            #expect(layout == TranscriptTurnLayout(
                prompt: .card("hi"), segments: [TranscriptSegment(work: [], question: nil)], tail: nil,
                showsFailure: true
            ))
            #expect(!layout.hasWork)
        }
    }

    @Test("Compact work leaves out thought runs and tool output; detail work shows them")
    func compactOmitsThoughtsAndResults() throws {
        let runs = [Self.run(0, .thought, "hmm"), Self.run(3, .message, "done")]
        let calls = [Self.call(1, content: #"[{"type":"content","content":{"type":"text","text":"ok"}}]"#)]

        let compact = try Self.layout(Self.turnRow(), runs: runs, calls: calls, in: .compact)
        let detail = try Self.layout(Self.turnRow(), runs: runs, calls: calls, in: .detail)

        #expect(compact.segments.map { $0.work.map(\.id) } == [[.entry(position: 1)]])
        #expect(detail.segments.map { $0.work.map(\.id) } == [[
            .entry(position: 0), .entry(position: 1), .result(position: 1),
        ]])
        #expect(compact.tail == runs[1])
        #expect(detail.tail == runs[1])
    }

    @Test("A typed Turn's prompt is a card in both modes")
    func userTurnPromptIsACard() throws {
        #expect(try Self.layout(Self.turnRow(), in: .compact).prompt == .card("go"))
        #expect(try Self.layout(Self.turnRow(), in: .detail).prompt == .card("go"))
    }

    @Test("A host Turn shows its label alone in the live Chat, and its label over the full prompt in the viewer")
    func hostTurnPrompt() throws {
        let turn = TurnRow(
            id: Self.turnID, sessionID: UUID(), userPrompt: "Write the agreed set of Issues now.",
            origin: TurnOrigin.hostRawValue, hostLabel: "Accept & Write Issues", createdAt: Self.now, updatedAt: Self.now
        )
        let compact = try Self.layout(turn, in: .compact)
        let detail = try Self.layout(turn, in: .detail)

        #expect(compact.prompt == .hostAction(label: "Accept & Write Issues"))
        #expect(detail.prompt == .hostDetail(
            label: "Accept & Write Issues", text: "Write the agreed set of Issues now."
        ))
        #expect(!compact.hasWork)
        #expect(!detail.hasWork)
        #expect(HostActionLine.symbolName == "gearshape")
    }

    @Test("Detail work shows no result row until the call has output")
    func detailSkipsEmptyResult() throws {
        let layout = try Self.layout(Self.turnRow(), calls: [Self.call(0)], in: .detail)
        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 0)]])
    }

    @Test("A Turn's only segment is keyed final; a segment closed by a question is keyed by its position")
    func segmentKeys() throws {
        let layout = try Self.layout(Self.turnRow(), calls: [Self.call(0)])
        #expect(layout.segments.map(\.key) == [.final])

        let question = ClosingQuestion(call: TranscriptToolCall(row: Self.call(3), output: ""), questions: [])
        #expect(TranscriptSegment(work: [], question: question).key == .closedBy(position: 3))
    }

    @Test("Each answered question closes a segment of the work before it, interim replies included")
    func splitsAtAnsweredQuestions() throws {
        let runs = [
            Self.run(0, .message, "Reading first."), Self.run(3, .thought, "hmm"), Self.run(6, .message, "Done."),
        ]
        let calls = [Self.call(1), try Self.question(2), Self.call(4), try Self.question(5, header: "Sync")]

        for mode in [TranscriptMode.compact, .detail] {
            let layout = try Self.layout(Self.turnRow(), runs: runs, calls: calls, in: mode)
            #expect(layout.segments.map(\.key) == [.closedBy(position: 2), .closedBy(position: 5), .final])
            #expect(layout.segments.map(\.question?.call.row.position) == [2, 5, nil])
            #expect(layout.segments.map { $0.questions.map(\.question.header) } == [["Storage"], ["Sync"], []])
            #expect(layout.segments.map(\.tools) == [1, 1, 0])
            #expect(layout.segments.map(\.steps) == [1, 1, 0])
            #expect(layout.tail == runs[2])
            #expect(!layout.hasWork)
        }
        let compact = try Self.layout(Self.turnRow(), runs: runs, calls: calls, in: .compact)
        #expect(compact.segments.map { $0.work.map(\.id) } == [
            [.entry(position: 0), .entry(position: 1)], [.entry(position: 4)], [],
        ])
        let detail = try Self.layout(Self.turnRow(), runs: runs, calls: calls, in: .detail)
        #expect(detail.segments.map { $0.work.map(\.id) } == [
            [.entry(position: 0), .entry(position: 1)], [.entry(position: 3), .entry(position: 4)], [],
        ])
    }

    @Test("Back-to-back questions close a segment with no work between them")
    func backToBackQuestions() throws {
        let calls = [Self.call(0), try Self.question(1), try Self.question(2, header: "Sync"), Self.call(3)]
        let layout = try Self.layout(Self.turnRow(), calls: calls)

        #expect(layout.segments.map(\.key) == [.closedBy(position: 1), .closedBy(position: 2), .final])
        #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 0)], [], [.entry(position: 3)]])
        #expect(layout.hasWork)
    }

    @Test("A question asked before any work closes an empty segment")
    func questionBeforeAnyWork() throws {
        let layout = try Self.layout(Self.turnRow(), calls: [try Self.question(0), Self.call(1)])

        #expect(layout.segments.map(\.key) == [.closedBy(position: 0), .final])
        #expect(layout.segments.map { $0.work.map(\.id) } == [[], [.entry(position: 1)]])
        #expect(layout.segments.first?.countsText == "")
        #expect(layout.tail == nil)
    }

    @Test("Pending and dismissed questions stay in the work as lines rather than splitting it")
    func pendingAndDismissedQuestionsDontSplit() throws {
        let reply = Self.run(0, .message, "One question first.")
        for status in ["in_progress", "failed"] {
            let layout = try Self.layout(
                Self.turnRow(durationMs: nil), runs: [reply],
                calls: [Self.call(1), try Self.question(2, status: status)]
            )
            #expect(layout.segments.map(\.key) == [.final])
            #expect(layout.segments.map { $0.work.map(\.id) } == [[.entry(position: 1), .entry(position: 2)]])
            #expect(layout.tail == reply)
        }
    }

    @Test("The tail is the latest reply after the last answered question; a reply before it stays folded")
    func tailAfterLastQuestion() throws {
        let before = Self.run(0, .message, "Before.")
        let after = Self.run(3, .message, "After.")
        let latest = Self.run(5, .message, "Latest.")
        let answered = try Self.layout(
            Self.turnRow(), runs: [before, after, latest], calls: [try Self.question(1), Self.call(2), Self.call(4)]
        )
        #expect(answered.tail == latest)
        #expect(answered.segments.map { $0.work.map(\.id) } == [
            [.entry(position: 0)], [.entry(position: 2), .entry(position: 3), .entry(position: 4)],
        ])

        // A running Turn whose latest reply came before its last question has no tail yet.
        let running = try Self.layout(
            Self.turnRow(durationMs: nil), runs: [before],
            calls: [try Self.question(1), Self.call(2, status: "in_progress")]
        )
        #expect(running.tail == nil)
        #expect(running.segments.map { $0.work.map(\.id) } == [[.entry(position: 0)], [.entry(position: 2)]])
    }

    @Test("Only the final segment's work makes the footer a disclosure")
    func hasWorkCoversTheFinalSegment() throws {
        let before = try Self.layout(Self.turnRow(), calls: [Self.call(0), try Self.question(1)])
        #expect(before.segments.map { $0.work.isEmpty } == [false, true])
        #expect(!before.hasWork)

        let after = try Self.layout(Self.turnRow(), calls: [try Self.question(0), Self.call(1)])
        #expect(after.hasWork)
    }

    @Test("A Turn without questions lays out as one final segment holding every entry bar the tail")
    func noQuestionsUnchanged() throws {
        let runs = [Self.run(0, .message, "Building."), Self.run(1, .thought, "hmm"), Self.run(4, .message, "Done.")]
        let calls = [Self.call(2), Self.call(3)]
        let layout = try Self.layout(Self.turnRow(), runs: runs, calls: calls, in: .detail)

        #expect(layout.segments.map(\.key) == [.final])
        #expect(layout.segments.map(\.question) == [nil])
        #expect(layout.segments.map { $0.work.map(\.id) } == [[
            .entry(position: 0), .entry(position: 1), .entry(position: 2), .entry(position: 3),
        ]])
        #expect(layout.tail == runs[2])
        #expect(layout.hasWork)
    }

    @Test("A segment's line counts its steps then its tools, as the footer does, leaving out a zero count")
    func segmentCountsText() {
        #expect(TranscriptSegment(work: [], question: nil, tools: 4, steps: 2).countsText == "2 steps · 4 tools")
        #expect(TranscriptSegment(work: [], question: nil, tools: 4).countsText == "4 tools")
        #expect(TranscriptSegment(work: [], question: nil, tools: 1, steps: 1).countsText == "1 step · 1 tool")
        #expect(TranscriptSegment(work: [], question: nil, steps: 3).countsText == "3 steps")
    }
}
