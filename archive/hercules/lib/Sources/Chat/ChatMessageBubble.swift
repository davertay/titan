import DAGGraphUI
import SwiftUI
import UISupport

/// One message in the DAG node language: a user prompt is an outlined, accent-tinted card in
/// `PulsingNodeView`'s resting look; a reply is bare full-width text; an error is a red callout in the
/// reply slot.
struct ChatMessageBubble: View {
    enum Role { case user, assistant }

    let role: Role
    let text: String
    var isError = false

    /// The DAG node's corner radius and resting look, with a hairline-weight stroke: the node's 3pt
    /// border is sized for a small ticket card and shouts on a card as wide as a prompt.
    static let promptCardMetrics = DAGGraphMetrics(nodeBorderWidth: 1.5)

    /// The share of the transcript's width a prompt card may take, so a long prompt still reads as a
    /// card rather than a banner.
    static let promptCardWidthFraction: CGFloat = 0.8

    var body: some View {
        if isError {
            HStack(alignment: .top, spacing: 6) {
                Image(systemName: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red)
                    .font(ChatTheme.bodyFont)
                markdown
                    .foregroundStyle(.red)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        } else if role == .assistant {
            markdown
                .frame(maxWidth: .infinity, alignment: .leading)
        } else {
            PulsingNodeView(color: .accentColor, metrics: Self.promptCardMetrics) {
                markdown
                    .padding(.horizontal, 12)
                    .padding(.vertical, 8)
            }
            .containerRelativeFrame(.horizontal, alignment: .leading) { length, _ in
                length * Self.promptCardWidthFraction
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    /// The bubble's text as block-level markdown in the chat theme, the one type system replies and
    /// prompts share in the live Chat and the transcript view alike. Selectable via `MarkdownText`.
    var markdown: MarkdownText {
        MarkdownText(text, theme: .chat)
    }
}

#if DEBUG

#Preview("User Prompt") {
    ChatMessageBubble(
        role: .user,
        text: "Add a **retry** button to the failure callout, and keep the message short.",
        isError: false
    ).padding()
}

#Preview("Agent Reply") {
    ChatMessageBubble(
        role: .assistant,
        text: "Done. `FailureCallout` now takes an optional `retry` action:\n\n- shown only when one is passed\n- labelled **Retry**",
        isError: false
    ).padding()
}

#Preview("Agent Error") {
    ChatMessageBubble(
        role: .assistant,
        text: "The agent process exited unexpectedly",
        isError: true
    ).padding()
}

#endif
