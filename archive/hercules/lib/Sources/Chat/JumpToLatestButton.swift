import SwiftUI
import UISupport

/// The pill floating bottom-centre over the live transcript while new content lies below the viewport.
struct JumpToLatestButton: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label("Jump to latest", systemImage: "arrow.down")
                .font(ChatTheme.secondaryFont)
        }
        .buttonStyle(.borderedProminent)
        .buttonBorderShape(.capsule)
        .controlSize(.small)
        .shadow(radius: 2)
    }
}

#if DEBUG

#Preview {
    JumpToLatestButton {}
        .padding()
}

#endif
