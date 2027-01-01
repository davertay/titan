import Agent
import Dependencies
import DependenciesTestSupport
import Foundation
import SQLiteData
import Store
import Testing
import Worktree

@testable import WorkflowContainer

// `.live` context would otherwise hand `createWorkflow` the real config file, and its branch prefix.
@Suite("Workflow deletion", .dependency(\.appConfigClient, .testValue))
struct WorkflowDeletionTests {
    private static let fixedDate = Date(timeIntervalSince1970: 1_700_000_000)

    @Test
    func removesFolderSoListingNoLongerReturnsIt() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let result = try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            #expect(FileManager.default.fileExists(atPath: data.directory.path))
            #expect(listWorkflows(root: root).count == 1)

            return deleteWorkflow(data: data, root: root)
        }

        // The clean git path leaves nothing to report.
        #expect(result.didGitCleanupSucceed)
        // The folder is gone, and the listing no longer surfaces the Workflow.
        let directory = root.appending(component: UUID(0).uuidString)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(listWorkflows(root: root).isEmpty)
    }

    @Test
    func removesTheWorktreesLiveBranch() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = LockIsolated<RemoveWorktreeRequest?>(nil)
        let readFrom = LockIsolated<URL?>(nil)
        let data = try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            try Self.setSlug("csv-export", of: data)
            withDependencies {
                // The first push renamed the branch.
                $0.worktreeClient.currentBranch = { @Sendable worktree in
                    readFrom.setValue(worktree)
                    return "hercules/csv-export"
                }
                $0.worktreeClient.remove = { @Sendable request in captured.setValue(request) }
            } operation: {
                deleteWorkflow(data: data, root: root)
            }
            return data
        }

        let request = try #require(captured.value)
        #expect(readFrom.value == data.directory.appending(component: "worktree"))
        #expect(request.worktree == data.directory.appending(component: "worktree"))
        #expect(request.branch == "hercules/csv-export")
    }

    @Test
    func removesTheBranchUnderThePrefixTheWorkflowWasCreatedWithAfterTheSettingChanged() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = LockIsolated<RemoveWorktreeRequest?>(nil)
        try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
            $0.appConfigClient = .inMemory(AppConfig(branchPrefix: "dt"))
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            try Self.setSlug("csv-export", of: data)
            withDependencies {
                $0.appConfigClient = .inMemory(AppConfig(branchPrefix: "other"))
                $0.worktreeClient.currentBranch = { @Sendable _ in "dt/csv-export" }
                $0.worktreeClient.remove = { @Sendable request in captured.setValue(request) }
            } operation: {
                deleteWorkflow(data: data, root: root)
            }
        }

        #expect(captured.value?.branch == "dt/csv-export")
    }

    @Test
    func removesTheBranchNamedForTheTitleWhenThereIsNoSlug() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = LockIsolated<RemoveWorktreeRequest?>(nil)
        try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            let database = try openWorkflowDatabase(at: data.directory)
            try database.write { db in
                try WorkflowRow.where { $0.id.eq(data.id) }.update { $0.title = "CSV Export" }.execute(db)
            }
            try database.close()
            withDependencies {
                $0.worktreeClient.currentBranch = { @Sendable _ in "hercules/csv-export" }
                $0.worktreeClient.remove = { @Sendable request in captured.setValue(request) }
            } operation: {
                deleteWorkflow(data: data, root: root)
            }
        }

        let request = try #require(captured.value)
        #expect(request.branch == "hercules/csv-export")
    }

    @Test(arguments: [
        // The user checked out one of their own branches in the worktree.
        "feature/my-work",
        // A branch that only looks like a Workflow's, but isn't this one's.
        "hercules/someone-else",
        // `git rev-parse --abbrev-ref HEAD` on a detached HEAD.
        "HEAD",
    ])
    func leavesABranchTheUserSwitchedToByHand(_ branch: String) throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        let captured = LockIsolated<RemoveWorktreeRequest?>(nil)
        let (data, result) = try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            try Self.setSlug("csv-export", of: data)
            let result = withDependencies {
                $0.worktreeClient.currentBranch = { @Sendable _ in branch }
                $0.worktreeClient.remove = { @Sendable request in captured.setValue(request) }
            } operation: {
                deleteWorkflow(data: data, root: root)
            }
            return (data, result)
        }

        // The worktree is still removed, but no branch goes with it.
        let request = try #require(captured.value)
        #expect(request.worktree == data.directory.appending(component: "worktree"))
        #expect(request.branch == nil)
        #expect(result.didGitCleanupSucceed)
        #expect(!FileManager.default.fileExists(atPath: data.directory.path))
        #expect(listWorkflows(root: root).isEmpty)
    }

    @Test
    func fallsBackToTheShortIDBranchWhenTheWorktreeCantBeRead() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        struct MissingWorktree: Error {}
        let captured = LockIsolated<RemoveWorktreeRequest?>(nil)
        let data = try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            withDependencies {
                $0.worktreeClient.currentBranch = { @Sendable _ in throw MissingWorktree() }
                $0.worktreeClient.remove = { @Sendable request in captured.setValue(request) }
            } operation: {
                deleteWorkflow(data: data, root: root)
            }
            return data
        }

        let request = try #require(captured.value)
        #expect(request.repo == URL(fileURLWithPath: "/path/to/repo"))
        #expect(request.worktree == data.directory.appending(component: "worktree"))
        // The first incrementing UUID is all-zeroes, so the short id is its leading eight zeroes.
        #expect(request.branch == "hercules/00000000")
    }

    @Test
    func stillRemovesFolderAndSignalsWhenGitRemoveFails() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        struct RemoveFailure: Error {}
        let result = try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            return withDependencies {
                $0.worktreeClient.remove = { @Sendable _ in throw RemoveFailure() }
            } operation: {
                deleteWorkflow(data: data, root: root)
            }
        }

        // The git failure is signalled to the caller...
        #expect(!result.didGitCleanupSucceed)
        #expect(try #require(result.gitCleanupError) is RemoveFailure)
        // ...but the folder is still gone — removal is the operation of record.
        let directory = root.appending(component: UUID(0).uuidString)
        #expect(!FileManager.default.fileExists(atPath: directory.path))
        #expect(listWorkflows(root: root).isEmpty)
    }

    @Test
    @MainActor
    func modelDestroyTearsDownCleanlyWithoutANotice() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            let model = WorkflowContainerModel(data: data)

            #expect(model.destroy() == true)
            // A clean teardown leaves no notice, and the Workflow is gone.
            #expect(model.cleanupNotice == nil)
            #expect(!FileManager.default.fileExists(atPath: data.directory.path))
            #expect(listWorkflows(root: root).isEmpty)
        }
    }

    @Test
    @MainActor
    func modelDestroySurfacesNoticeButStillRemovesOnGitFailure() throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        struct RemoveFailure: Error {}
        try withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            let model = WorkflowContainerModel(data: data)

            withDependencies {
                $0.worktreeClient.remove = { @Sendable _ in throw RemoveFailure() }
            } operation: {
                // The removal is still treated as done — destroy returns false only to flag the notice.
                #expect(model.destroy() == false)
            }

            #expect(model.cleanupNotice != nil)
            #expect(!FileManager.default.fileExists(atPath: data.directory.path))
            #expect(listWorkflows(root: root).isEmpty)
        }
    }

    @Test
    @MainActor
    func modelRegistersOpenWorkflowOnConstruction() async throws {
        let root = Self.makeTempDir()
        defer { try? FileManager.default.removeItem(at: root) }

        try await withDependencies {
            $0.context = .live
            $0.uuid = .incrementing
            $0.date.now = Self.fixedDate
            $0.worktreeClient = .testValue
        } operation: {
            let data = try createWorkflow(repo: URL(fileURLWithPath: "/path/to/repo"), root: root)
            let registry = OpenWorkflowRegistry()
            #expect(registry.isOpen(data.id) == false)

            let model = WorkflowContainerModel(data: data, registry: registry)
            await Task.megaYield()
            #expect(registry.isOpen(data.id))
            // Hold the model past the assertion so its registration isn't torn down early.
            withExtendedLifetime(model) {}
        }
    }

    private static func setSlug(_ slug: String, of data: WorkflowWindowData) throws {
        let database = try openWorkflowDatabase(at: data.directory)
        defer { try? database.close() }
        try database.write { db in
            try WorkflowRow.where { $0.id.eq(data.id) }.update { $0.slug = slug }.execute(db)
        }
    }

    private static func makeTempDir() -> URL {
        FileManager.default.temporaryDirectory
            .appendingPathComponent("WorkflowContainerTests-\(UUID().uuidString)", isDirectory: true)
    }
}
