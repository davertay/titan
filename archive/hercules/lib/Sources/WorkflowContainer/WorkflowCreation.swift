import Agent
import Dependencies
import Foundation
import SQLiteData
import Store
import Worktree

/// The root under which every Workflow directory lives: `~/.hercules/workflows/`.
public func defaultWorkflowsRoot() -> URL {
    URL.homeDirectory.appending(path: ".hercules/workflows")
}

/// Creates a Workflow for `repo`: a directory under `root`, its `Store` database, a `workflow` row, and
/// a git worktree on a fresh `<prefix>/<short-id>` branch, which Validate renames to `<prefix>/<slug>` just
/// before the first push. The prefix is the config's ``AppConfig/branchPrefix`` at creation, recorded on
/// the row. Atomic — a failed worktree creation rolls
/// back the directory and row so no half-built Workflow is left behind.
public func createWorkflow(
    repo: URL,
    root: URL = defaultWorkflowsRoot()
) throws -> WorkflowWindowData {
    @Dependency(\.uuid) var uuid
    @Dependency(\.date.now) var now
    @Dependency(\.worktreeClient) var worktreeClient
    @Dependency(\.appConfigClient) var appConfigClient

    let id = uuid()
    let directory = root.appending(component: id.uuidString)
    let database = try openWorkflowDatabase(at: directory)

    let timestamp = now
    let row = WorkflowRow(
        id: id,
        repoPath: repo.path,
        branchPrefix: appConfigClient.load().resolvedBranchPrefix,
        createdAt: timestamp,
        updatedAt: timestamp
    )
    do {
        try database.write { db in
            try WorkflowRow.insert { row }
                .execute(db)
        }

        try worktreeClient.create(
            CreateWorktreeRequest(
                repo: repo,
                worktree: workflowWorktree(in: directory),
                branch: row.createdBranch
            )
        )
    } catch {
        // Roll back the whole directory (which holds the database, and so the row).
        try? database.close()
        try? FileManager.default.removeItem(at: directory)
        throw error
    }

    try? database.close()
    return WorkflowWindowData(id: id, directory: directory, repoPath: repo.path)
}

/// The outcome of ``deleteWorkflow(data:root:)``. The folder removal is the operation of record and
/// always runs, so the Workflow disappears regardless; ``gitCleanupError`` is non-nil when a git step
/// (worktree/branch removal or prune) failed, letting the caller show a brief non-blocking notice.
public struct DeleteWorkflowResult: Sendable {
    public let gitCleanupError: (any Error)?

    public init(gitCleanupError: (any Error)? = nil) {
        self.gitCleanupError = gitCleanupError
    }

    /// `true` when every git cleanup step succeeded.
    public var didGitCleanupSucceed: Bool { gitCleanupError == nil }
}

/// Tears down the Workflow identified by `data`, mirroring ``createWorkflow(repo:root:)``. The sequence
/// is: remove the git worktree and its dedicated branch (see ``ownedBranch(id:directory:worktree:)``),
/// `rm -rf` the Workflow folder under `root` (its database and all Artifacts), then best-effort
/// `git worktree prune` in the repo. Folder removal is the operation of record: a git failure does not abort the teardown — the
/// folder is removed regardless and the failure is reported via ``DeleteWorkflowResult/gitCleanupError``
/// so the Workflow always disappears.
@discardableResult
public func deleteWorkflow(data: WorkflowWindowData, root: URL = defaultWorkflowsRoot()) -> DeleteWorkflowResult {
    @Dependency(\.worktreeClient) var worktreeClient

    let directory = root.appending(component: data.id.uuidString)
    let repo = URL(fileURLWithPath: data.repoPath)

    let worktree = workflowWorktree(in: directory)
    // Read before the worktree goes: the first push may have renamed the branch to `<prefix>/<slug>`.
    let branch = ownedBranch(id: data.id, directory: directory, worktree: worktree)

    var gitCleanupError: (any Error)?

    do {
        try worktreeClient.remove(RemoveWorktreeRequest(repo: repo, worktree: worktree, branch: branch))
    } catch {
        gitCleanupError = error
    }

    try? FileManager.default.removeItem(at: directory)

    do {
        try worktreeClient.prune(repo)
    } catch {
        // Keep the first git failure if there was one; otherwise surface the prune failure.
        if gitCleanupError == nil { gitCleanupError = error }
    }

    return DeleteWorkflowResult(gitCleanupError: gitCleanupError)
}

/// The branch deleting the Workflow deletes along with its worktree: whatever the worktree has checked
/// out, but only when that is the Workflow's own — the `<prefix>/<short-id>` it was created on, or the
/// `<prefix>/<slug>` the first push renamed it to, under the prefix recorded on its row. A branch the user
/// switched to by hand, or a detached HEAD, is left alone (`nil`). `<prefix>/<short-id>` when the worktree
/// can't be read.
private func ownedBranch(id: UUID, directory: URL, worktree: URL) -> String? {
    @Dependency(\.worktreeClient) var worktreeClient

    let database = try? openWorkflowDatabase(at: directory)
    defer { try? database?.close() }
    let row = try? database?.read { db in
        try WorkflowRow.where { $0.id.eq(id) }.fetchOne(db)
    }
    // Without a row to read, the default prefix is the best guess.
    let createdBranch = row?.createdBranch ?? originalBranch(for: id, prefix: defaultBranchPrefix)
    guard let current = try? worktreeClient.currentBranch(worktree) else { return createdBranch }
    if current == createdBranch { return current }
    return current == row?.sluggedBranch ? current : nil
}

/// The deterministic worktree location: a `worktree/` subdirectory. A pure convention, not persisted.
public func workflowWorktree(in directory: URL) -> URL {
    directory.appending(component: "worktree")
}
