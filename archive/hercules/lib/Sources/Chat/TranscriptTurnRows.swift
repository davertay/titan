import Foundation
import SwiftUI
import UISupport

/// One Turn's rows, laid out flat into the enclosing stack from its ``TranscriptTurnLayout``: the
/// prompt; then for each segment an answered question closed, its line, its work while it is `expanded`
/// and the question's row; then the Turn's activity footer and its final segment's work while that is
/// `expanded`; then its latest reply, the failure bubble when the Turn errored, and the hairline closing
/// the Turn. Interim replies in the work are dimmed. The footer discloses the final segment's work and
/// is a plain line when there is none; a closed segment with no work has no line. Shared by the live
/// chat (`compact`) and the read-only transcript view (`detail`).
struct TranscriptTurnRows: View {
    let turn: TranscriptTurn
    var mode: TranscriptMode = .compact
    /// The segments showing their work, across the enclosing transcript. Owned by the transcript, so it
    /// survives the lazy stack recycling the Turn's rows.
    @Binding var expanded: Set<TranscriptSegmentID>

    var body: some View {
        let layout = turn.layout(in: mode)
        switch layout.prompt {
        case .card(let text):
            ChatMessageBubble(role: .user, text: text)
        case .hostAction(let label):
            HostActionLine(label: label)
        case .hostDetail(let label, let text):
            VStack(alignment: .leading, spacing: 6) {
                HostActionLine(label: label)
                ChatMessageBubble(role: .user, text: text)
            }
        }
        ForEach(layout.segments.dropLast(), id: \.key) { segment in
            if !segment.work.isEmpty {
                let isExpanded = isExpanded(segment)
                WorkDisclosure(isExpanded: isExpanded) {
                    Text(segment.countsText)
                        .font(ChatTheme.secondaryFont)
                }
                .foregroundStyle(.secondary)
                if isExpanded.wrappedValue {
                    work(of: segment)
                }
            }
            QuestionAnswerRow(questions: segment.questions, mode: mode)
        }
        if let final = layout.segments.last {
            let isExpanded = isExpanded(final)
            TurnActivityFooter(turn: turn, isExpanded: layout.hasWork ? isExpanded : nil)
            if layout.hasWork && isExpanded.wrappedValue {
                work(of: final)
            }
        }
        if let tail = layout.tail {
            ChatMessageBubble(role: .assistant, text: tail.text)
        }
        if layout.showsFailure {
            ChatMessageBubble(role: .assistant, text: TranscriptTurn.failureText, isError: true)
        }
        Divider()
    }

    /// Whether `segment`'s work shows.
    private func isExpanded(_ segment: TranscriptSegment) -> Binding<Bool> {
        $expanded.isExpanded(TranscriptSegmentID(turn, segment))
    }

    /// `segment`'s work, in position order.
    private func work(of segment: TranscriptSegment) -> some View {
        ForEach(segment.work) { row in
            switch row {
            case .reply(let run):
                ChatMessageBubble(role: .assistant, text: run.text)
                    .foregroundStyle(.secondary)
            case .thought(let run):
                ThinkingRow(text: run.text)
            case .toolCall(let call):
                switch mode {
                case .compact: ToolCallLine(call: call)
                case .detail: ToolCallDetail(call: call)
                }
            case .toolResult(let call):
                ToolResultRow(text: call.output)
            }
        }
    }
}

/// One segment of one Turn, as a transcript keys which segments it shows expanded.
struct TranscriptSegmentID: Hashable {
    let turnID: UUID
    let key: Key

    /// Which segment of its Turn, keyed so it stays put while a live Turn's questions are answered: an
    /// open footer stays open, and a newly closed segment starts collapsed.
    enum Key: Hashable {
        /// The segment closed by the answered question at this position.
        case closedBy(position: Int)
        /// The work after the Turn's last answered question, disclosed by its footer.
        case final
    }
}

extension TranscriptSegmentID {
    /// `segment` of `turn`.
    init(_ turn: TranscriptTurn, _ segment: TranscriptSegment) {
        self.init(turnID: turn.id, key: segment.key)
    }
}

extension Binding where Value == Set<TranscriptSegmentID> {
    /// Whether segment `id`'s work shows, read from and written to this set.
    func isExpanded(_ id: TranscriptSegmentID) -> Binding<Bool> {
        Binding<Bool>(
            get: { wrappedValue.contains(id) },
            set: { isExpanded in
                if isExpanded {
                    wrappedValue.insert(id)
                } else {
                    wrappedValue.remove(id)
                }
            }
        )
    }
}

#if DEBUG

/// `turns` stacked as a transcript lays them out in `mode`, all collapsed or all expanded to start.
private struct TurnsPreview: View {
    let mode: TranscriptMode
    let turns: [TranscriptTurn]

    @State private var expanded: Set<TranscriptSegmentID>

    init(mode: TranscriptMode, turns: [TranscriptTurn] = PreviewData.shared.turns, expandsAll: Bool = false) {
        self.mode = mode
        self.turns = turns
        _expanded = State(
            initialValue: expandsAll
                ? Set(turns.flatMap { turn in turn.layout(in: mode).segments.map { TranscriptSegmentID(turn, $0) } })
                : []
        )
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                ForEach(turns) { turn in
                    TranscriptTurnRows(turn: turn, mode: mode, expanded: $expanded)
                }
            }
            .padding()
        }
        .frame(width: 520, height: 760)
    }
}

#Preview("Compact — collapsed") {
    TurnsPreview(mode: .compact)
}

#Preview("Compact — expanded") {
    TurnsPreview(mode: .compact, expandsAll: true)
}

#Preview("Detail — collapsed") {
    TurnsPreview(mode: .detail)
}

#Preview("Detail — expanded") {
    TurnsPreview(mode: .detail, expandsAll: true)
}

#Preview("Running — latest reply above tool calls") {
    TurnsPreview(mode: .compact, turns: [PreviewData.sharedActive.working], expandsAll: true)
}

#Preview("No work — prompt and reply") {
    TurnsPreview(mode: .compact, turns: [PreviewData.shared.replied])
}

#Preview("Errored mid-tool") {
    TurnsPreview(mode: .compact, turns: [PreviewData.shared.brokeMidTool], expandsAll: true)
}

#Preview("Hercules tools — compact") {
    TurnsPreview(mode: .compact, turns: [PreviewData.shared.herculesTools], expandsAll: true)
}

#Preview("Hercules tools — detail") {
    TurnsPreview(mode: .detail, turns: [PreviewData.shared.herculesTools], expandsAll: true)
}

#Preview("Answered questions — compact") {
    TurnsPreview(mode: .compact, turns: [PreviewData.shared.asked], expandsAll: true)
}

#Preview("Answered questions — detail") {
    TurnsPreview(mode: .detail, turns: [PreviewData.shared.asked], expandsAll: true)
}

#Preview("Split at questions — compact, collapsed") {
    TurnsPreview(mode: .compact, turns: PreviewData.shared.splitAtQuestions)
}

#Preview("Split at questions — compact, expanded") {
    TurnsPreview(mode: .compact, turns: PreviewData.shared.splitAtQuestions, expandsAll: true)
}

#Preview("Split at questions — detail, collapsed") {
    TurnsPreview(mode: .detail, turns: PreviewData.shared.splitAtQuestions)
}

#Preview("Split at questions — detail, expanded") {
    TurnsPreview(mode: .detail, turns: PreviewData.shared.splitAtQuestions, expandsAll: true)
}

#Preview("Split at questions — running") {
    TurnsPreview(mode: .compact, turns: PreviewData.sharedActive.splitAtQuestions, expandsAll: true)
}

#Preview("Question pending, then dismissed") {
    TurnsPreview(
        mode: .compact, turns: [PreviewData.sharedActive.asking, PreviewData.shared.dismissed], expandsAll: true
    )
}

#endif
