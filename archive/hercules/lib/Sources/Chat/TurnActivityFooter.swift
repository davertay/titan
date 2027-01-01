import DAGGraphUI
import SwiftUI
import UISupport

/// A Turn's succinct activity readout in the DAG ticket cards' footer: elapsed, steps, tools, cost once
/// done, and what the Turn is doing right now in place of a spinner. It is the live Chat's only running
/// signal, so it shows from the moment the Turn starts, ticking from 0s on its own clock while the Turn
/// is unfinished. Given `isExpanded`, the whole line is the disclosure for the Turn's work, led by a
/// chevron; without it, the line is plain and starts flush left.
struct TurnActivityFooter: View {
    let turn: TranscriptTurn
    /// Whether the Turn's work shows; `nil` when there is no work to disclose.
    var isExpanded: Binding<Bool>?

    @State private var ticker = TickClock()

    var body: some View {
        // A stable container, so the clock's lifecycle survives the line becoming a button when the
        // Turn's first work lands.
        VStack(alignment: .leading, spacing: 0) {
            if let isExpanded {
                WorkDisclosure(isExpanded: isExpanded) { readout }
            } else {
                readout
            }
        }
        .foregroundStyle(.secondary)
        .onAppear { if !turn.isFinished { ticker.start() } }
        .onChange(of: turn.isFinished) { _, isFinished in
            if isFinished { ticker.stop() } else { ticker.start() }
        }
        .onDisappear { ticker.stop() }
    }

    private var readout: some View {
        NodeActivityFooter(
            activity: turn.activity(clock: ticker.now),
            runningIndicator: .live(turn.liveState),
            font: ChatTheme.secondaryFont
        )
    }
}

/// A line that discloses some of a Turn's work: `label` led by a chevron that turns down while the work
/// shows. The footer's disclosure, and each closed segment's line.
struct WorkDisclosure<Label: View>: View {
    @Binding var isExpanded: Bool
    @ViewBuilder let label: Label

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            HStack(spacing: 6) {
                Image(systemName: "chevron.right")
                    .font(ChatTheme.secondaryFont)
                    .imageScale(.small)
                    .rotationEffect(.degrees(isExpanded ? 90 : 0))
                    .animation(.default, value: isExpanded)
                label
            }
            .contentShape(.rect)
        }
        .buttonStyle(.plain)
        .help(isExpanded ? "Hide the work" : "Show the work")
        .accessibilityValue(isExpanded ? "Expanded" : "Collapsed")
    }
}

#if DEBUG

#Preview("Finished") {
    TurnActivityFooter(turn: PreviewData.shared.replied)
        .padding()
}

#Preview("Live") {
    TurnActivityFooter(turn: PreviewData.sharedActive.replied)
        .padding()
}

#Preview("Disclosure") {
    @Previewable @State var isExpanded = false
    TurnActivityFooter(turn: PreviewData.shared.explored, isExpanded: $isExpanded)
        .padding()
}

#endif
