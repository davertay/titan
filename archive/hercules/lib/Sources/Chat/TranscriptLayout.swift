import Store

/// How much of a Turn a surface shows. Both modes read the same ``TranscriptTurn``, so the surfaces
/// differ only in how much of it they render.
enum TranscriptMode {
    /// The live Chat: replies, and each tool call as one line. Thought runs, tool output and raw input
    /// are left to the viewer.
    case compact
    /// The transcript viewer: thought runs too, and each tool call's title, raw input and full output.
    case detail
}

/// One row a Turn's entries lay out as in a ``TranscriptMode``.
enum TranscriptRow: Identifiable, Equatable {
    case reply(MessageRunRow)
    /// Detail only.
    case thought(MessageRunRow)
    /// A tool call: one line in compact mode; its title and raw input in detail mode. Never an answered
    /// `ask_user` call, which closes its segment as the segment's question instead.
    case toolCall(TranscriptToolCall)
    /// A tool call's text output, in full. Detail only, and only once there is some.
    case toolResult(TranscriptToolCall)

    enum ID: Hashable {
        case entry(position: Int)
        case result(position: Int)
    }

    var id: ID {
        switch self {
        case .reply(let run), .thought(let run): .entry(position: run.position)
        case .toolCall(let call): .entry(position: call.row.position)
        case .toolResult(let call): .result(position: call.row.position)
        }
    }
}

/// How a Turn's prompt lays out in a ``TranscriptMode``.
enum TranscriptPrompt: Equatable {
    /// A typed prompt, in its card, in either mode.
    case card(String)
    /// A host Turn in the live Chat: its label as an action line, the prompt itself left to the viewer.
    case hostAction(label: String)
    /// A host Turn in the viewer: its label as a heading line over the full prompt, so the whole
    /// instruction stays inspectable.
    case hostDetail(label: String, text: String)
}

/// How a whole Turn lays out in a ``TranscriptMode``: its prompt, the work it did split at each answered
/// question, then its latest reply and, when it errored, the failure bubble.
struct TranscriptTurnLayout: Equatable {
    let prompt: TranscriptPrompt
    /// The Turn's work, in position order: one segment closed by each answered question, then the
    /// ``TranscriptSegmentID/Key/final`` segment after the last of them, which is the only one in a Turn
    /// without questions.
    let segments: [TranscriptSegment]
    /// The Turn's latest reply run after its last answered question, running or finished; `nil` while it
    /// has none there.
    let tail: MessageRunRow?
    /// Whether the failure bubble shows: on every errored Turn, below the tail if there is one.
    let showsFailure: Bool

    /// Whether the final segment has work, so the footer discloses it rather than being a plain line. A
    /// closed segment's work is disclosed by its own line.
    var hasWork: Bool { segments.last.map { !$0.work.isEmpty } ?? false }
}

/// An answered `ask_user` call that closes a segment of a Turn's work, with the questions it asked and
/// their answers, decoded once as the Turn lays out.
struct ClosingQuestion: Equatable {
    let call: TranscriptToolCall
    let questions: [AnsweredQuestion]
}

/// One stretch of a Turn's work, closed by the question that ended it, if any.
struct TranscriptSegment: Equatable {
    /// The stretch's entries' rows bar the tail's, in position order, so any reply here is an interim
    /// one.
    let work: [TranscriptRow]
    /// The answered question that closed this stretch; `nil` for the final one.
    let question: ClosingQuestion?
    /// How many tool calls the stretch's entries are, counted from the entries so either mode agrees.
    var tools = 0
    /// How many message and thought runs the stretch's entries are, the tail's not among them.
    var steps = 0

    /// The questions the closing call asked, each with its answer; empty for the final stretch.
    var questions: [AnsweredQuestion] { question?.questions ?? [] }

    /// What this stretch is keyed by within its Turn: the position of the question that closed it, or
    /// `final` for the stretch after the last one. Neither shifts as later questions are answered.
    var key: TranscriptSegmentID.Key {
        question.map { .closedBy(position: $0.call.row.position) } ?? .final
    }

    /// What a closed segment's disclosure line reads, in the footer's vocabulary and order and leaving out
    /// a zero count: `2 steps · 4 tools`, `1 tool`.
    var countsText: String {
        [(steps, "step"), (tools, "tool")]
            .filter { count, _ in count > 0 }
            .map { count, noun in "\(count) \(noun)\(count == 1 ? "" : "s")" }
            .joined(separator: " · ")
    }
}

extension TranscriptTurn {
    /// How this Turn lays out in `mode`. Each answered question closes a segment of the work before it;
    /// pending and dismissed ones stay in the work as lines. The latest reply run after the last answered
    /// question is the tail, and every other entry is work, so an earlier reply stays folded in position
    /// order rather than rendering below a later question. Errors are never recorded as reply text, so a
    /// reply on an errored Turn is a normal reply cut short later; the failure bubble shows below it
    /// rather than the reply being error-styled.
    func layout(in mode: TranscriptMode) -> TranscriptTurnLayout {
        let questions = entries.map(\.closingQuestion)
        let lastQuestion = questions.lastIndex { $0 != nil }
        let replies = entries[(lastQuestion.map { $0 + 1 } ?? entries.startIndex)...].compactMap {
            entry -> MessageRunRow? in
            if case .reply(let run) = entry { run } else { nil }
        }
        let tail = replies.last
        var segments: [TranscriptSegment] = []
        var stretch: [TranscriptEntry] = []
        for (entry, question) in zip(entries, questions) where entry.id != tail?.position {
            if let question {
                segments.append(segment(of: stretch, closedBy: question, in: mode))
                stretch = []
            } else {
                stretch.append(entry)
            }
        }
        segments.append(segment(of: stretch, closedBy: nil, in: mode))
        return TranscriptTurnLayout(
            prompt: promptRow(in: mode),
            segments: segments,
            tail: tail,
            showsFailure: row.isError
        )
    }

    /// `stretch` as the segment `question` closed, in `mode`.
    private func segment(
        of stretch: [TranscriptEntry], closedBy question: ClosingQuestion?, in mode: TranscriptMode
    ) -> TranscriptSegment {
        let tally = stretch.activityTally
        return TranscriptSegment(
            work: stretch.flatMap { rows(of: $0, in: mode) }, question: question, tools: tally.tools,
            steps: tally.steps
        )
    }

    /// How this Turn's prompt lays out in `mode`, by who authored it.
    private func promptRow(in mode: TranscriptMode) -> TranscriptPrompt {
        switch (row.originValue, mode) {
        case (.user, _): .card(prompt)
        case (.host(let label), .compact): .hostAction(label: label)
        case (.host(let label), .detail): .hostDetail(label: label, text: prompt)
        }
    }

    /// The rows `entry` lays out as in `mode`.
    private func rows(of entry: TranscriptEntry, in mode: TranscriptMode) -> [TranscriptRow] {
        switch (entry, mode) {
        case (.reply(let run), _):
            [.reply(run)]
        case (.thought, .compact):
            []
        case (.thought(let run), .detail):
            [.thought(run)]
        case (.toolCall(let call), .compact):
            [.toolCall(call)]
        case (.toolCall(let call), .detail):
            call.output.isEmpty ? [.toolCall(call)] : [.toolCall(call), .toolResult(call)]
        }
    }
}

private extension TranscriptEntry {
    /// This entry as the question it closes a segment of the work with, when it is an answered
    /// `ask_user` call.
    var closingQuestion: ClosingQuestion? {
        guard case .toolCall(let call) = self, let questions = call.answeredQuestions else { return nil }
        return ClosingQuestion(call: call, questions: questions)
    }
}
