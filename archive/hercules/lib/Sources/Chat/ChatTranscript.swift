import SwiftUI

/// The scrolling conversation, a composable unit with no window chrome — a non-chat-only host can
/// embed just this as a panel. It reads what the transcript shows off its ``ChatEngine`` and hands it to
/// ``LiveTranscript``, which previews without one.
public struct ChatTranscript: View {
    let engine: ChatEngine
    /// An explicit Turn list overriding `engine.turns`, used by the Allocate small path to render only
    /// the carve turns (the grill turns filtered out). `nil` renders the engine's full transcript.
    let turns: [TranscriptTurn]?

    public init(engine: ChatEngine, turns: [TranscriptTurn]? = nil) {
        self.engine = engine
        self.turns = turns
    }

    public var body: some View {
        LiveTranscript(
            turns: turns ?? engine.turns,
            errorText: engine.errorText,
            pendingQuestion: engine.pendingQuestion,
            isRunning: engine.isRunning
        )
    }
}
