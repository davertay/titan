import SwiftUI

#if canImport(AppKit)
import AppKit
#endif

/// Confirmation that a Phase's Artifact was saved — a title, the file's name, and Open and Reveal in
/// Finder buttons. Shared by every Phase that writes a markdown Artifact the user may want to come back to.
public struct ArtifactSavedBanner: View {
    let title: String
    let url: URL
    let windowData: () -> ArtifactWindowData

    @Environment(\.openWindow) private var openWindow

    /// `windowData` builds the viewer window's value when Open is pressed, so a newly opened window is
    /// titled with the Workflow's name as of then. An already-open window is brought to the front as is.
    public init(title: String, url: URL, windowData: @escaping () -> ArtifactWindowData) {
        self.title = title
        self.url = url
        self.windowData = windowData
    }

    public var body: some View {
        HStack(spacing: 8) {
            Image(systemName: "checkmark.circle.fill")
                .foregroundStyle(.green)
            VStack(alignment: .leading, spacing: 1) {
                Text(title)
                    .font(.callout.weight(.medium))
                Text(url.lastPathComponent)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            Button("Open") {
                openWindow(value: windowData())
            }
            #if canImport(AppKit)
            Button("Reveal in Finder") {
                NSWorkspace.shared.activateFileViewerSelecting([url])
            }
            #endif
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

#if DEBUG

#Preview {
    let url = URL(fileURLWithPath: "/tmp/phases/design/summary.md")
    ArtifactSavedBanner(title: "Design summary saved", url: url) {
        ArtifactWindowData(url: url, kind: .designSummary, workflowName: "hercules")
    }
    .frame(width: 640)
}

#endif
