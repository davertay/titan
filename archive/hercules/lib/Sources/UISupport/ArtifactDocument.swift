import Foundation
import Observation

/// The markdown an Artifact viewer window shows, read from disk and kept current as the file changes —
/// the user editing it elsewhere, or the agent regenerating it. Kept apart from the view so loading and
/// watching can be tested on their own.
@MainActor
@Observable
public final class ArtifactDocument {
    public enum Content: Equatable, Sendable {
        /// Not read yet.
        case loading
        case loaded(String)
        /// The file is missing or couldn't be read as UTF-8 text.
        case missing
    }

    public let url: URL
    public private(set) var content: Content = .loading
    /// Dropping the watcher, here or when the document goes away, stops it and closes its descriptors.
    @ObservationIgnored private var watcher: FileWatcher?

    public init(url: URL) {
        self.url = url
    }

    /// Reads the file, replacing ``content`` with its text or ``Content/missing``.
    public func load() {
        let latest: Content
        if let markdown = try? String(contentsOf: url, encoding: .utf8) {
            latest = .loaded(markdown)
        } else {
            latest = .missing
        }
        if latest != content {
            content = latest
        }
    }

    /// Reads the file, then re-reads it whenever it's written, replaced, deleted or recreated until
    /// ``stopWatching()``.
    public func startWatching() {
        if watcher == nil {
            watcher = FileWatcher(url: url) { [weak self] in self?.load() }
        }
        load()
    }

    public func stopWatching() {
        watcher?.cancel()
        watcher = nil
    }
}
