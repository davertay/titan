import SwiftUI

#if canImport(AppKit)
import AppKit
#endif

/// Read-only viewer windows for markdown Artifacts, one per ``ArtifactWindowData``. Open one with
/// `openWindow(value:)`.
public struct ArtifactWindowScene: Scene {
    public init() {}

    public var body: some Scene {
        WindowGroup(for: ArtifactWindowData.self) { $data in
            if let data {
                ArtifactWindowHost(data: data)
            }
        }
        .defaultSize(width: 760, height: 800)
    }
}

/// Owns the per-window ``ArtifactDocument`` in `@State` so it survives view-graph updates.
private struct ArtifactWindowHost: View {
    let data: ArtifactWindowData
    @State private var document: ArtifactDocument

    init(data: ArtifactWindowData) {
        self.data = data
        _document = State(initialValue: ArtifactDocument(url: data.url))
    }

    var body: some View {
        ArtifactDocumentView(document: document)
            .navigationTitle(data.windowTitle)
            .toolbar {
                #if canImport(AppKit)
                ToolbarItem(placement: .primaryAction) {
                    Button("Reveal in Finder", systemImage: "folder") {
                        NSWorkspace.shared.activateFileViewerSelecting([data.url])
                    }
                    .help("Show the file in Finder")
                }
                #endif
            }
            .onAppear { document.startWatching() }
            .onDisappear { document.stopWatching() }
    }
}

struct ArtifactDocumentView: View {
    let document: ArtifactDocument

    var body: some View {
        switch document.content {
        case .loading:
            Color.clear
        case let .loaded(markdown):
            ScrollView {
                MarkdownText(markdown)
                    .frame(maxWidth: 720, alignment: .leading)
                    .padding(.horizontal, 32)
                    .padding(.vertical, 24)
                    .frame(maxWidth: .infinity)
            }
        case .missing:
            ContentUnavailableView {
                Label("File not found", systemImage: "doc.questionmark")
            } description: {
                Text(document.url.path)
                    .textSelection(.enabled)
            }
        }
    }
}
