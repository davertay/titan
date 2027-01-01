import Dependencies
import Foundation
import SQLiteData
import Store
import Testing
import Worktree

@testable import Design
@testable import WorkflowContainer

@Suite("Workflow title")
struct WorkflowTitleTests {
    private let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test
    func formatterUsesBareRepoNameWhenTitleEmpty() {
        #expect(workflowWindowDisplayTitle(repoPath: "/Users/me/projects/hercules", title: "") == "hercules")
    }

    @Test
    func formatterTreatsWhitespaceTitleAsEmpty() {
        #expect(workflowWindowDisplayTitle(repoPath: "/repo/hercules", title: "   ") == "hercules")
    }

    @Test
    func formatterIgnoresRepoNameWhenTitlePresent() {
        #expect(
            workflowWindowDisplayTitle(repoPath: "/Users/me/projects/hercules", title: "Add settings")
                == "Add settings"
        )
    }

    @Test
    func formatterFallsBackWhenRepoPathEmpty() {
        #expect(workflowWindowDisplayTitle(repoPath: "", title: "") == "Workflow")
        #expect(workflowWindowDisplayTitle(repoPath: "", title: "Named") == "Named")
    }

    @Test
    @MainActor
    func updatingTitlePersistsAndFlowsToDisplayTitle() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let id = UUID(0)
        let model = withDependencies {
            $0.date.now = fixedDate
        } operation: {
            WorkflowContainerModel(
                data: WorkflowWindowData(
                    id: id,
                    directory: root.appending(component: id.uuidString),
                    repoPath: "/Users/me/projects/hercules"
                )
            )
        }
        let database = try #require(model.database)

        try await database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: id, repoPath: "/Users/me/projects/hercules", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        try await model.$workflowRow.load()

        // Unnamed: displays the bare repo name.
        #expect(model.rawTitle == "")
        #expect(model.title == "hercules")

        withDependencies {
            $0.date.now = fixedDate
        } operation: {
            model.updateTitle("  Add settings  ")
        }
        try await model.$workflowRow.load()

        // Persisted trimmed, and the display title now carries the repo-name prefix.
        #expect(model.rawTitle == "Add settings")
        #expect(model.title == "Add settings")
    }

    @Test
    func draftLeavesAnUnnamedWorkflowEmpty() {
        let draft = WorkflowNameDraft(title: "", slug: "")

        #expect(draft.title == "")
        #expect(draft.slug == "")
        #expect(draft.slugPlaceholder(fallback: "00000000") == "00000000")
    }

    @Test
    func draftSlugFollowsTheTitleUntilEditedByHand() {
        var draft = WorkflowNameDraft(title: "", slug: "")

        draft.title = "Human-readable PR"
        #expect(draft.slug == "human-readable-pr")
        draft.title = "Human-readable PR branch naming!"
        #expect(draft.slug == "human-readable-pr-branch-naming")

        draft.slug = "pr-branches"
        draft.title = "Something else"
        #expect(draft.slug == "pr-branches")
        #expect(!draft.slugFollowsTitle)
    }

    @Test
    func draftKeepsFollowingWhenTheSlugIsSetToItsCurrentValue() {
        var draft = WorkflowNameDraft(title: "", slug: "")
        draft.title = "Add settings"
        draft.slug = "add-settings"
        draft.title = "Add settings sheet"

        #expect(draft.slug == "add-settings-sheet")
    }

    @Test
    func draftPlaceholderShowsTheSlugTheTitleWouldGive() {
        var draft = WorkflowNameDraft(title: "", slug: "")
        draft.slug = "custom"
        draft.title = "Add settings"

        #expect(draft.slugPlaceholder(fallback: "00000000") == "add-settings")
    }

    @Test
    func draftOnlyFollowsAStoredSlugThatMatchesItsTitle() {
        var matching = WorkflowNameDraft(title: "Add settings", slug: "add-settings")
        matching.title = "Add settings sheet"
        #expect(matching.slug == "add-settings-sheet")

        var custom = WorkflowNameDraft(title: "Add settings", slug: "settings")
        custom.title = "Add settings sheet"
        #expect(custom.slug == "settings")
    }

    @Test
    @MainActor
    func updatingSlugPersistsItSlugified() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, _) = try await makeModel(root: root)
        #expect(model.rawSlug == "")

        withDependencies {
            $0.date.now = fixedDate
        } operation: {
            model.updateSlug("  Human-readable PR branches!  ")
        }
        try await model.$workflowRow.load()

        #expect(model.rawSlug == "human-readable-pr-branches")
    }

    @Test
    @MainActor
    func theSlugLocksOncePushedOrAPullRequestIsStored() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, database) = try await makeModel(root: root)
        #expect(!model.isSlugLocked)

        try database.setPushedCommit(workflowID: model.id, sha: "abc123", now: fixedDate)
        try await model.$workflowRow.load()
        #expect(model.isSlugLocked)

        let (prModel, prDatabase) = try await makeModel(root: root.appending(component: "pr"))
        try prDatabase.setPullRequest(
            workflowID: prModel.id,
            number: 7,
            url: URL(string: "https://github.com/acme/widgets/pull/7")!,
            now: fixedDate
        )
        try await prModel.$workflowRow.load()
        #expect(prModel.isSlugLocked)
    }

    @Test
    @MainActor
    func liveBranchNameReadsTheWorktreeAndFallsBackToTheOriginalBranch() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, _) = try await makeModel(root: root)

        let live = withDependencies {
            $0.worktreeClient.currentBranch = { _ in "hercules/add-settings" }
        } operation: {
            model.liveBranchName()
        }
        #expect(live == "hercules/add-settings")

        struct NoWorktree: Error {}
        let fallback = withDependencies {
            $0.worktreeClient.currentBranch = { _ in throw NoWorktree() }
        } operation: {
            model.liveBranchName()
        }
        #expect(fallback == "hercules/00000000")
    }

    @Test
    @MainActor
    func updatingTheNameSavesTheTitleAndSlugTogether() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, _) = try await makeModel(root: root)

        withDependencies {
            $0.date.now = fixedDate
        } operation: {
            model.updateName(title: "  Add settings  ", slug: "Add Settings!")
        }
        try await model.$workflowRow.load()

        #expect(model.rawTitle == "Add settings")
        #expect(model.rawSlug == "add-settings")
    }

    @Test
    @MainActor
    func updatingTheNameLeavesALockedSlugAlone() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, database) = try await makeModel(root: root)
        model.updateSlug("add-settings")
        try database.setPushedCommit(workflowID: model.id, sha: "abc123", now: fixedDate)
        try await model.$workflowRow.load()

        model.updateName(title: "Add settings sheet", slug: "add-settings-sheet")
        try await model.$workflowRow.load()

        #expect(model.rawTitle == "Add settings sheet")
        #expect(model.rawSlug == "add-settings")
    }

    @Test
    @MainActor
    func usingTheSuggestedNameSavesBothAndPutsItAway() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, _) = try await makeModel(root: root)
        let design = try #require(model.designModel)
        design.nameSuggestion = WorkflowNameSuggestion(title: "PR branch names", slug: "pr-branch-names")
        #expect(model.nameSuggestion != nil)

        // The user edits the suggestion before using it.
        withDependencies {
            $0.date.now = fixedDate
        } operation: {
            model.useNameSuggestion(title: "  PR branches  ", slug: "PR Branches!")
        }
        try await model.$workflowRow.load()

        #expect(model.rawTitle == "PR branches")
        #expect(model.rawSlug == "pr-branches")
        #expect(model.nameSuggestion == nil)
    }

    @Test
    @MainActor
    func keepingTheCurrentNameChangesNothing() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, _) = try await makeModel(root: root)
        model.updateTitle("Add settings")
        model.updateSlug("add-settings")
        let design = try #require(model.designModel)
        design.nameSuggestion = WorkflowNameSuggestion(title: "PR branch names", slug: "pr-branch-names")

        model.keepCurrentName()
        try await model.$workflowRow.load()

        #expect(model.rawTitle == "Add settings")
        #expect(model.rawSlug == "add-settings")
        #expect(model.nameSuggestion == nil)
    }

    @Test
    @MainActor
    func usingTheSuggestedNameLeavesALockedSlugAlone() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let (model, database) = try await makeModel(root: root)
        try database.setPushedCommit(workflowID: model.id, sha: "abc123", now: fixedDate)
        try await model.$workflowRow.load()
        let design = try #require(model.designModel)
        design.nameSuggestion = WorkflowNameSuggestion(title: "PR branch names", slug: "pr-branch-names")

        model.useNameSuggestion(title: "PR branch names", slug: "pr-branch-names")
        try await model.$workflowRow.load()

        #expect(model.rawTitle == "PR branch names")
        #expect(model.rawSlug == "")
    }

    @MainActor
    private func makeModel(root: URL) async throws -> (WorkflowContainerModel, any DatabaseWriter) {
        let id = UUID(0)
        let model = withDependencies {
            $0.date.now = fixedDate
        } operation: {
            WorkflowContainerModel(
                data: WorkflowWindowData(
                    id: id,
                    directory: root.appending(component: id.uuidString),
                    repoPath: "/Users/me/projects/hercules"
                )
            )
        }
        let database = try #require(model.database)
        try await database.write { db in
            try WorkflowRow.insert {
                WorkflowRow(id: id, repoPath: "/Users/me/projects/hercules", createdAt: fixedDate, updatedAt: fixedDate)
            }
            .execute(db)
        }
        try await model.$workflowRow.load()
        return (model, database)
    }

    private static func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkflowTitleTests-\(UUID().uuidString)", isDirectory: true)
    }
}
