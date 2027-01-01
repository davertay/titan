import Foundation
import Testing

@testable import UISupport

@MainActor
@Suite("ArtifactDocument")
struct ArtifactDocumentTests {
    private func temporaryDirectory() throws -> URL {
        let directory = FileManager.default.temporaryDirectory
            .appending(path: "ArtifactDocumentTests-\(UUID().uuidString)", directoryHint: .isDirectory)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        return directory
    }

    /// Truncates and rewrites the existing file, keeping its inode.
    private func writeInPlace(_ text: String, to url: URL) throws {
        let handle = try FileHandle(forWritingTo: url)
        defer { try? handle.close() }
        try handle.truncate(atOffset: 0)
        try handle.write(contentsOf: Data(text.utf8))
    }

    /// Writes a sibling temp file, then renames it over `url`.
    private func replaceAtomically(_ text: String, at url: URL) throws {
        let temporary = url.deletingLastPathComponent().appending(path: ".\(UUID().uuidString).tmp")
        try Data(text.utf8).write(to: temporary)
        #expect(rename(temporary.path, url.path) == 0)
    }

    /// Polls until the document shows `expected`, giving up after `timeout` so a missed event fails the
    /// test rather than hanging it.
    private func waitUntil(
        _ document: ArtifactDocument,
        shows expected: ArtifactDocument.Content,
        timeout: Duration = .seconds(5)
    ) async -> Bool {
        let clock = ContinuousClock()
        let deadline = clock.now.advanced(by: timeout)
        while document.content != expected {
            guard clock.now < deadline else { return false }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return true
    }

    @Test("Loading reads the file's contents")
    func loadsContents() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "summary.md")
        try "# Summary\n\nBody text.".write(to: url, atomically: true, encoding: .utf8)

        let document = ArtifactDocument(url: url)
        #expect(document.content == .loading)
        document.load()

        #expect(document.content == .loaded("# Summary\n\nBody text."))
    }

    @Test("A missing file reports the missing state")
    func reportsMissingFile() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }

        let document = ArtifactDocument(url: directory.appending(path: "prd.md"))
        document.load()

        #expect(document.content == .missing)
    }

    @Test("A watched document picks up an in-place rewrite")
    func picksUpInPlaceRewrite() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "summary.md")
        try "First".write(to: url, atomically: true, encoding: .utf8)

        let document = ArtifactDocument(url: url)
        document.startWatching()
        defer { document.stopWatching() }
        #expect(document.content == .loaded("First"))

        try writeInPlace("Second", to: url)
        #expect(await waitUntil(document, shows: .loaded("Second")))
    }

    @Test("A watched document picks up an atomic replace, then keeps picking up edits")
    func picksUpAtomicReplace() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "prd.md")
        try "First".write(to: url, atomically: true, encoding: .utf8)

        let document = ArtifactDocument(url: url)
        document.startWatching()
        defer { document.stopWatching() }

        try replaceAtomically("Replaced", at: url)
        #expect(await waitUntil(document, shows: .loaded("Replaced")))

        // The watch followed the path to the new file, not the old one the rename unlinked.
        try writeInPlace("Edited after replace", to: url)
        #expect(await waitUntil(document, shows: .loaded("Edited after replace")))
    }

    @Test("A watched document shows a deleted file as missing, and recovers when it reappears")
    func recoversFromDeletion() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "summary.md")
        try "First".write(to: url, atomically: true, encoding: .utf8)

        let document = ArtifactDocument(url: url)
        document.startWatching()
        defer { document.stopWatching() }

        try FileManager.default.removeItem(at: url)
        #expect(await waitUntil(document, shows: .missing))

        try "Back again".write(to: url, atomically: true, encoding: .utf8)
        #expect(await waitUntil(document, shows: .loaded("Back again")))

        try writeInPlace("Edited after return", to: url)
        #expect(await waitUntil(document, shows: .loaded("Edited after return")))
    }

    @Test("A watched document is released when its last reference drops")
    func watchingDoesNotRetainDocument() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let url = directory.appending(path: "summary.md")
        try "First".write(to: url, atomically: true, encoding: .utf8)

        var document: ArtifactDocument? = ArtifactDocument(url: url)
        weak let weakDocument = document
        document?.startWatching()
        document = nil

        #expect(weakDocument == nil)
    }

    @Test("The window title names the Workflow and the Artifact")
    func windowTitle() {
        let url = URL(fileURLWithPath: "/tmp/summary.md")
        #expect(
            ArtifactWindowData(url: url, kind: .designSummary, workflowName: "hercules").windowTitle
                == "hercules — Design Summary"
        )
        #expect(ArtifactWindowData(url: url, kind: .prd, workflowName: "Add settings").windowTitle == "Add settings — PRD")
    }

    @Test("A viewer window is identified by its Artifact, not the Workflow's name")
    func windowIdentity() {
        let url = URL(fileURLWithPath: "/tmp/summary.md")
        let before = ArtifactWindowData(url: url, kind: .designSummary, workflowName: "hercules")
        let renamed = ArtifactWindowData(url: url, kind: .designSummary, workflowName: "Add settings")
        #expect(before == renamed)
        #expect(before.hashValue == renamed.hashValue)

        #expect(before != ArtifactWindowData(url: url, kind: .prd, workflowName: "hercules"))
        #expect(
            before != ArtifactWindowData(url: URL(fileURLWithPath: "/tmp/prd.md"), kind: .designSummary, workflowName: "hercules")
        )
    }
}
