import Agent
import Foundation
import SwiftUI

/// The live, scrolling conversation, drawn from plain values rather than a ``ChatEngine``: the Turns, the
/// engine's error, the question waiting on the user, and whether a Turn is running. ``ChatTranscript``
/// reads these off its engine; previews hand them in directly.
struct LiveTranscript: View {
    let turns: [TranscriptTurn]
    let errorText: String?
    let pendingQuestion: PendingQuestion?
    /// Whether a Turn is running, so a jump to the latest never animates against a growing reply.
    let isRunning: Bool

    @State private var follow = TranscriptFollow()
    @State private var expanded: Set<TranscriptSegmentID> = []

    /// What has landed in the transcript so far. New content lands in the last Turn or as a new one,
    /// so comparing the last Turn whole catches streamed text without comparing the whole transcript.
    /// The pending question is part of it, so a newly arrived card always counts as content.
    private var content: TranscriptContent {
        TranscriptContent(
            turnCount: turns.count,
            lastTurn: turns.last,
            errorText: errorText,
            pendingQuestionID: pendingQuestion?.id
        )
    }

    private static let bottomID = "bottom"

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView([.vertical]) {
                LazyVStack(alignment: .leading, spacing: 12) {
                    ForEach(turns) { turn in
                        TranscriptTurnRows(turn: turn, expanded: disclosures)
                    }
                    if let errorText {
                        ChatMessageBubble(role: .assistant, text: errorText, isError: true)
                    }
                    // Pinned below the conversation rather than rendered as a row of it: the Transcript
                    // records the tool call and its result through the generic path like any other tool,
                    // and this is the live control, which is why it can simply vanish when it is answered.
                    if let pendingQuestion {
                        ChatQuestionCard(pending: pendingQuestion)
                    }
                    Spacer()
                        .frame(height: 6)
                        .id(Self.bottomID)
                }
                .padding()
            }
            // The one follow path. The documented `.defaultScrollAnchor` modifiers do not work here, so
            // whenever the bottom moves away from a following viewport — a reply growing, a new Turn, a
            // question card — it is pinned back to the bottom anchor, without animation so a growing row
            // never fights one in flight.
            .onScrollGeometryChange(for: TranscriptViewport.self, of: { TranscriptViewport($0) }) { old, new in
                if follow.viewportChanged(from: old, to: new) {
                    proxy.scrollTo(Self.bottomID, anchor: .bottom)
                }
            }
            .onChange(of: content) { _, _ in follow.contentArrived() }
            .overlay(alignment: .bottom) {
                if follow.showsJumpToLatest {
                    JumpToLatestButton { jumpToLatest(proxy: proxy) }
                        .padding(.bottom, 10)
                }
            }
        }
    }

    /// The segments showing their work. Toggling any of them stops following first, in the same
    /// transaction as the change and so before the new layout reaches `onScrollGeometryChange`, so the
    /// clicked disclosure line stays put instead of the viewport snapping to the bottom.
    private var disclosures: Binding<Set<TranscriptSegmentID>> {
        Binding(
            get: { expanded },
            set: { newValue in
                follow.disclosureToggled()
                expanded = newValue
            }
        )
    }

    /// Scrolls to the bottom and resumes following. Animated only while no Turn is running, so the jump
    /// never races a growing reply.
    private func jumpToLatest(proxy: ScrollViewProxy) {
        follow.jumpToLatest()
        if isRunning {
            proxy.scrollTo(Self.bottomID, anchor: .bottom)
        } else {
            withAnimation {
                proxy.scrollTo(Self.bottomID, anchor: .bottom)
            }
        }
    }
}

/// What has landed in the live transcript, compared to tell when new content arrives.
private struct TranscriptContent: Equatable {
    let turnCount: Int
    let lastTurn: TranscriptTurn?
    let errorText: String?
    let pendingQuestionID: UUID?
}

#if DEBUG

#Preview("Conversation") {
    LiveTranscript(turns: PreviewData.shared.turns, errorText: nil, pendingQuestion: nil, isRunning: false)
        .frame(width: 520, height: 760)
}

#Preview("Running") {
    LiveTranscript(turns: PreviewData.sharedActive.turns, errorText: nil, pendingQuestion: nil, isRunning: true)
        .frame(width: 520, height: 760)
}

#Preview("Engine error") {
    LiveTranscript(
        turns: PreviewData.shared.turns,
        errorText: "The agent process exited unexpectedly.",
        pendingQuestion: nil,
        isRunning: false
    )
    .frame(width: 520, height: 760)
}

#Preview("Question waiting") {
    LiveTranscript(
        turns: PreviewData.sharedActive.turns,
        errorText: nil,
        pendingQuestion: PendingQuestion(
            questions: [
                Question(
                    header: "Storage",
                    question: "How should offline notes be stored?",
                    options: [
                        Question.Option(label: "Use SQLite", description: "A real database, migrations and all"),
                        Question.Option(label: "Use a flat file", description: "One JSON blob, rewritten on save"),
                    ]
                )
            ],
            complete: { _ in }
        ),
        isRunning: true
    )
    .frame(width: 520, height: 760)
}

#endif
