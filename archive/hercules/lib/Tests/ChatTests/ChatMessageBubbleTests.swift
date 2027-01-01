import DAGGraphUI
import Foundation
import Testing
import UISupport

@testable import Chat

@MainActor
@Suite("ChatMessageBubble")
struct ChatMessageBubbleTests {

    @Test("Prompts, replies and errors all render through MarkdownText in the chat theme")
    func bubblesUseChatTheme() {
        let bubbles = [
            ChatMessageBubble(role: .user, text: "**do** the thing"),
            ChatMessageBubble(role: .assistant, text: "## Done\n\n- `make test`"),
            ChatMessageBubble(role: .assistant, text: TranscriptTurn.failureText, isError: true),
        ]
        for bubble in bubbles {
            #expect(bubble.markdown.theme == .chat)
            #expect(bubble.markdown.markdown == bubble.text)
        }
    }

    @Test("The prompt card borrows the DAG node's corner radius")
    func promptCardUsesNodeCornerRadius() {
        #expect(ChatMessageBubble.promptCardMetrics.nodeCornerRadius == DAGGraphMetrics.default.nodeCornerRadius)
    }
}
