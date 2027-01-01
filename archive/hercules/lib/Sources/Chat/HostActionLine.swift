import SwiftUI
import UISupport

/// A host Turn's prompt as one line: a gear and the label of the button that sent it, in the tool-call
/// lines' secondary style, so an instruction nobody typed doesn't read as the user's.
struct HostActionLine: View {
    let label: String

    static let symbolName = "gearshape"

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: Self.symbolName)
            Text(label)
                .lineLimit(1)
        }
        .font(ChatTheme.secondaryFont)
        .foregroundStyle(.secondary)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG

#Preview("Short label") {
    HostActionLine(label: "Generate Design Summary")
        .padding()
        .frame(width: 460)
}

#Preview("Truncated label") {
    HostActionLine(label: "Accept the carved Issues, write them to GitHub and open the Execute Phase for the Workflow")
        .padding()
        .frame(width: 300)
}

#endif
