import Foundation

/// Calls `onChange` on the main queue whenever the file at `url` is written in place, replaced (written to
/// a temp file, then renamed over), deleted or created. Watching stops, and its descriptors close, on
/// ``cancel()`` or when the watcher goes away.
///
/// Two kqueue sources do the work. One is on the file itself, for in-place writes; a delete or rename
/// leaves its descriptor on the old file, so it re-opens the path and watches again. The other is on the
/// parent directory, whose entries change when the file is replaced, deleted or (re)created — that's
/// what picks the file back up after it was briefly or permanently gone.
// @unchecked Sendable: its sources fire on the main queue and it's otherwise only touched from the main
// actor; deinit runs after the last reference drops.
final class FileWatcher: @unchecked Sendable {
    private let url: URL
    private let onChange: @MainActor () -> Void
    private var fileSource: (any DispatchSourceFileSystemObject)?
    private var directorySource: (any DispatchSourceFileSystemObject)?

    init(url: URL, onChange: @escaping @MainActor () -> Void) {
        self.url = url
        self.onChange = onChange
        directorySource = makeSource(path: url.deletingLastPathComponent().path, events: .write) { [weak self] in
            self?.directoryChanged()
        }
        watchFile()
    }

    deinit {
        cancel()
    }

    /// Stops watching and closes both descriptors. Idempotent.
    func cancel() {
        fileSource?.cancel()
        fileSource = nil
        directorySource?.cancel()
        directorySource = nil
    }

    /// (Re-)opens the path and watches whatever file sits there now, or nothing if it's gone.
    private func watchFile() {
        fileSource?.cancel()
        fileSource = makeSource(path: url.path, events: [.write, .extend, .delete, .rename]) { [weak self] in
            self?.fileChanged()
        }
    }

    private func fileChanged() {
        guard let events = fileSource?.data else { return }
        if !events.isDisjoint(with: [.delete, .rename]) {
            watchFile()
        }
        notify()
    }

    /// An entry in the directory changed. The file may have been replaced or have just reappeared, so
    /// watch whatever is at the path now.
    private func directoryChanged() {
        watchFile()
        notify()
    }

    private func notify() {
        MainActor.assumeIsolated { onChange() }
    }

    private func makeSource(
        path: String,
        events: DispatchSource.FileSystemEvent,
        handler: @escaping @Sendable () -> Void
    ) -> (any DispatchSourceFileSystemObject)? {
        let descriptor = open(path, O_EVTONLY)
        guard descriptor >= 0 else { return nil }
        let source = DispatchSource.makeFileSystemObjectSource(
            fileDescriptor: descriptor,
            eventMask: events,
            queue: .main
        )
        source.setEventHandler(handler: handler)
        source.setCancelHandler { close(descriptor) }
        source.resume()
        return source
    }
}
