import SwiftUI

struct ThinkingRow: View {
    let text: String

    var body: some View {
        HStack(alignment: .top, spacing: 6) {
            Image(systemName: "brain")
                .font(.caption)
                .foregroundStyle(.secondary)
            Text(text)
                .font(.callout)
                .italic()
                .foregroundStyle(.secondary)
                .textSelection(.enabled)
            Spacer(minLength: 0)
        }
    }
}

#if DEBUG

#Preview("One line") {
    ThinkingRow(text: "Start from the PRD, then find where the artifact is written and who reads it.")
        .padding()
        .frame(width: 460)
}

#Preview("Wrapping") {
    ThinkingRow(
        text: """
            The summary is written by a host Turn, so the Store should already hold its path. If it doesn't, \
            Allocate must be reading the file some other way — check AllocateModel before touching the writer.
            """
    )
    .padding()
    .frame(width: 320)
}

#endif
