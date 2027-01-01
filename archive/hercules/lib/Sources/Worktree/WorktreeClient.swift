import Dependencies
import DependenciesMacros
import Foundation

public struct CreateWorktreeRequest: Sendable, Equatable {
    public let repo: URL
    public let worktree: URL
    public let branch: String

    public init(repo: URL, worktree: URL, branch: String) {
        self.repo = repo
        self.worktree = worktree
        self.branch = branch
    }
}

public struct RemoveWorktreeRequest: Sendable, Equatable {
    public let repo: URL
    public let worktree: URL
    /// The branch to delete along with the worktree; `nil` leaves every branch in place.
    public let branch: String?

    public init(repo: URL, worktree: URL, branch: String?) {
        self.repo = repo
        self.worktree = worktree
        self.branch = branch
    }
}

/// How far a worktree's HEAD trails `origin/<base>` while it has no commits of its own.
public struct BaseLag: Sendable, Equatable {
    /// The default branch, e.g. `main`.
    public let base: String
    /// The commits HEAD is behind `origin/<base>`.
    public let behind: Int

    public init(base: String, behind: Int) {
        self.base = base
        self.behind = behind
    }
}

/// Provisions git worktrees for Workflows. The live value shells out to git; test and preview values
/// are no-ops so they can build Workflows against placeholder repo paths without touching git.
@DependencyClient
public struct WorktreeClient: Sendable {
    /// Adds a worktree on a new, untracked branch cut from the newer of the repo's local default branch
    /// and `origin/<base>` (see ``worktreeStartPoint(base:hasOriginBase:baseContainsOriginBase:)``).
    public var create: @Sendable (_ request: CreateWorktreeRequest) throws -> Void
    /// Pushes the worktree's current branch to `origin` with upstream tracking
    /// (`git push -u --force-with-lease`), so the action is re-runnable after a rebase rewrites history
    /// without clobbering unexpected remote work.
    public var push: @Sendable (_ worktree: URL) throws -> Void
    /// The GitHub compare URL for opening a PR from the worktree's branch against the default base,
    /// deriving owner/repo from `origin` (ssh or https).
    public var compareURL: @Sendable (_ worktree: URL) throws -> URL
    /// Brings the worktree's branch up to date by fetching `origin` and rebasing onto `origin/<base>`.
    /// A genuine conflict throws ``WorktreeError/rebaseConflict(base:)`` and leaves the worktree
    /// untouched (the rebase is aborted); a rebase that refuses to start rethrows the underlying
    /// ``GitError``.
    public var rebaseOntoBase: @Sendable (_ worktree: URL) throws -> Void
    /// Fetches `origin`, then reports how far the worktree's HEAD trails `origin/<base>` — only when HEAD
    /// is a strict ancestor of it (no commits of its own). `nil` when up to date or when HEAD has its own
    /// commits. Throws when the fetch or a git query fails.
    public var baseLag: @Sendable (_ worktree: URL) throws -> BaseLag?
    /// Fast-forwards the worktree to `origin/<base>` (`git merge --ff-only`), without fetching — it follows
    /// a ``baseLag`` check that just fetched, so the remote-tracking ref is current. Throws ``GitError``
    /// when git refuses, e.g. local changes the merge would overwrite.
    public var fastForwardToBase: @Sendable (_ worktree: URL) throws -> Void
    /// Tears down a Workflow's worktree and, when the request names one, its dedicated branch, leaving no
    /// trace in the user's repo. Removal is forced because committed or dirty work otherwise refuses it.
    public var remove: @Sendable (_ request: RemoveWorktreeRequest) throws -> Void
    /// Prunes stale worktree administrative entries (`git worktree prune`), run after a worktree
    /// directory is removed.
    public var prune: @Sendable (_ repo: URL) throws -> Void
    /// The worktree's current commit (`git rev-parse HEAD`). Execute reads it either side of an Issue's
    /// run to confirm the agent committed — HEAD advancing is the sole evidence of work.
    public var headSHA: @Sendable (_ worktree: URL) throws -> String
    /// The commit `origin`'s copy of the worktree's branch points at, as last fetched or pushed
    /// (`git rev-parse refs/remotes/origin/<branch>`). Reads the local remote-tracking ref — no network.
    public var remoteTrackingSHA: @Sendable (_ worktree: URL) throws -> String
    /// Whether the worktree has uncommitted changes (`git status --porcelain` is non-empty). Throws on a
    /// genuine git error (non-zero exit), distinct from a clean tree's empty-but-successful output.
    public var isDirty: @Sendable (_ worktree: URL) throws -> Bool
    /// The worktree's checked-out branch (`git rev-parse --abbrev-ref HEAD`).
    public var currentBranch: @Sendable (_ worktree: URL) throws -> String
    /// Renames the worktree's checked-out branch (`git branch -m <branch>`). Validate gives the
    /// `hercules/<short-id>` branch its `hercules/<slug>` name with it, just before the first push.
    public var renameBranch: @Sendable (_ worktree: URL, _ branch: String) throws -> Void
    /// Whether `branch` already exists, either locally (`git show-ref --verify refs/heads/<branch>`) or on
    /// `origin` (`git ls-remote --heads origin`). Reaches the network; throws when `origin` can't be read.
    public var branchExists: @Sendable (_ worktree: URL, _ branch: String) throws -> Bool
}

extension WorktreeClient: DependencyKey {
    public static let liveValue = WorktreeClient(
        create: { request in
            let startPoint = try LiveGit.worktreeStartPoint(in: request.repo)
            // `--no-track` so a branch cut from `origin/<base>` doesn't take it as its upstream; Validate's
            // first `push -u` sets the real one.
            try LiveGit.run(
                [
                    "-C", request.repo.path, "worktree", "add", "--no-track", "-b", request.branch,
                    request.worktree.path, startPoint,
                ]
            )
        },
        push: { worktree in
            let branch = try LiveGit.currentBranch(in: worktree)
            try LiveGit.run(["-C", worktree.path, "push", "-u", "--force-with-lease", "origin", branch])
        },
        compareURL: { worktree in
            let branch = try LiveGit.currentBranch(in: worktree)
            let base = try LiveGit.defaultBranch(in: worktree)
            let remote = try LiveGit.capture(["-C", worktree.path, "remote", "get-url", "origin"])
            guard let url = gitHubCompareURL(remote: remote, base: base, branch: branch) else {
                throw WorktreeError.unsupportedRemote(remote)
            }
            return url
        },
        rebaseOntoBase: { worktree in
            // base == origin/HEAD; revisit if Workflows ever cut from a non-default branch
            let base = try LiveGit.defaultBranch(in: worktree)
            // Fetch every remote-tracking ref so `origin/<base>` is current.
            try LiveGit.run(["-C", worktree.path, "fetch", "origin"])
            do {
                try LiveGit.run(["-C", worktree.path, "rebase", "origin/\(base)"])
            } catch let error as GitError {
                // Classify by the exit status of `git rebase --abort`, not by sniffing stderr.
                if LiveGit.succeeds(["-C", worktree.path, "rebase", "--abort"]) {
                    // Abort succeeded → a rebase was genuinely in progress → real conflict. The abort
                    // restored the branch via ORIG_HEAD, so the worktree is untouched.
                    throw WorktreeError.rebaseConflict(base: base)
                }
                // Abort failed ("no rebase in progress") → the rebase refused to start (e.g. a dirty
                // worktree) → rethrow git's original error and stderr.
                throw error
            }
        },
        baseLag: { worktree in
            let base = try LiveGit.defaultBranch(in: worktree)
            try LiveGit.run(["-C", worktree.path, "fetch", "origin"])
            let originBase = "origin/\(base)"
            guard try LiveGit.capture(["-C", worktree.path, "rev-list", "--count", "\(originBase)..HEAD"]) == "0"
            else { return nil }
            let count = try LiveGit.capture(["-C", worktree.path, "rev-list", "--count", "HEAD..\(originBase)"])
            guard let behind = Int(count), behind > 0 else { return nil }
            return BaseLag(base: base, behind: behind)
        },
        fastForwardToBase: { worktree in
            let base = try LiveGit.defaultBranch(in: worktree)
            try LiveGit.run(["-C", worktree.path, "merge", "--ff-only", "origin/\(base)"])
        },
        remove: { request in
            try LiveGit.run(["-C", request.repo.path, "worktree", "remove", "--force", request.worktree.path])
            if let branch = request.branch {
                try LiveGit.run(["-C", request.repo.path, "branch", "-D", branch])
            }
        },
        prune: { repo in
            try LiveGit.run(["-C", repo.path, "worktree", "prune"])
        },
        headSHA: { worktree in
            try LiveGit.capture(["-C", worktree.path, "rev-parse", "HEAD"])
        },
        remoteTrackingSHA: { worktree in
            let branch = try LiveGit.currentBranch(in: worktree)
            return try LiveGit.capture(["-C", worktree.path, "rev-parse", "refs/remotes/origin/\(branch)"])
        },
        isDirty: { worktree in
            try !LiveGit.capture(["-C", worktree.path, "status", "--porcelain"]).isEmpty
        },
        currentBranch: { worktree in
            try LiveGit.currentBranch(in: worktree)
        },
        renameBranch: { worktree, branch in
            try LiveGit.run(["-C", worktree.path, "branch", "-m", branch])
        },
        branchExists: { worktree, branch in
            let ref = "refs/heads/\(branch)"
            if LiveGit.succeeds(["-C", worktree.path, "show-ref", "--verify", "--quiet", ref]) {
                return true
            }
            // The full ref, so only an exact match counts rather than any branch ending in `branch`.
            return try !LiveGit.capture(["-C", worktree.path, "ls-remote", "--heads", "origin", ref]).isEmpty
        }
    )

    public static let testValue = WorktreeClient(
        create: { _ in },
        push: { _ in },
        compareURL: { _ in URL(string: "https://github.com/owner/repo/compare/main...branch?expand=1")! },
        rebaseOntoBase: { _ in },
        baseLag: { _ in nil },
        fastForwardToBase: { _ in },
        remove: { _ in },
        prune: { _ in },
        // A fixed SHA means HEAD never appears to advance, so tests must opt into a successful run by
        // stubbing `headSHA` to return distinct values — the safe default is "no work was verified".
        headSHA: { _ in "HEAD" },
        remoteTrackingSHA: { _ in "HEAD" },
        isDirty: { _ in false },
        currentBranch: { _ in "branch" },
        renameBranch: { _, _ in },
        branchExists: { _, _ in false }
    )

    public static let previewValue = WorktreeClient(
        create: { _ in },
        push: { _ in },
        compareURL: { _ in URL(string: "https://github.com/owner/repo/compare/main...branch?expand=1")! },
        rebaseOntoBase: { _ in },
        baseLag: { _ in nil },
        fastForwardToBase: { _ in },
        remove: { _ in },
        prune: { _ in },
        headSHA: { _ in "HEAD" },
        remoteTrackingSHA: { _ in "HEAD" },
        isDirty: { _ in false },
        currentBranch: { _ in "branch" },
        renameBranch: { _, _ in },
        branchExists: { _, _ in false }
    )
}

/// The ref a new Workflow's worktree is cut from: the newer of local `<base>` and `origin/<base>`. Local
/// `<base>` wins only when it already contains `origin/<base>`, keeping any unpushed local commits; when
/// origin is ahead or the two have diverged, `origin/<base>` wins as the source of truth for PRs. With no
/// `origin/<base>` to compare against, it's the local `<base>`.
/// - Parameters:
///   - base: The default branch — the one `origin/HEAD` names, else the repo's checked-out branch.
///   - hasOriginBase: Whether `origin/HEAD` resolved and `origin/<base>` exists locally.
///   - baseContainsOriginBase: Whether `origin/<base>` is an ancestor of (or equal to) local `<base>`.
func worktreeStartPoint(base: String, hasOriginBase: Bool, baseContainsOriginBase: Bool) -> String {
    guard hasOriginBase, !baseContainsOriginBase else { return base }
    return "origin/\(base)"
}

/// Builds the GitHub compare URL (`.../compare/<base>...<branch>?expand=1`) that pre-fills a PR, deriving
/// `owner/repo` from an `origin` remote in either ssh (`git@github.com:owner/repo.git`) or https
/// (`https://github.com/owner/repo.git`) form. Returns `nil` when the remote isn't a recognised GitHub URL.
public func gitHubCompareURL(remote: String, base: String, branch: String) -> URL? {
    guard let slug = gitHubSlug(from: remote) else { return nil }
    return URL(string: "https://github.com/\(slug)/compare/\(base)...\(branch)?expand=1")
}

/// Extracts the `owner/repo` slug from a GitHub remote URL, tolerating ssh/https/git schemes and a
/// trailing `.git`.
func gitHubSlug(from remote: String) -> String? {
    var string = remote.trimmingCharacters(in: .whitespacesAndNewlines)
    if string.hasSuffix(".git") { string = String(string.dropLast(4)) }
    // ssh shorthand `git@github.com:owner/repo`, or any scheme ending `github.com/owner/repo`.
    for separator in ["github.com:", "github.com/"] {
        if let range = string.range(of: separator) {
            let slug = String(string[range.upperBound...])
            return slug.isEmpty ? nil : slug
        }
    }
    return nil
}

public enum WorktreeError: Error, LocalizedError, CustomStringConvertible {
    case unsupportedRemote(String)
    case rebaseConflict(base: String)
    case branchExists(String)

    public var description: String {
        switch self {
        case .unsupportedRemote(let remote):
            "The `origin` remote isn't a recognised GitHub URL, so a compare URL can't be built: \(remote)"
        case .rebaseConflict(let base):
            "Your branch conflicts with `\(base)`. Resolve the conflicts manually, then open the PR again."
        case .branchExists(let branch):
            "Branch \(branch) already exists — change the slug in Workflow Settings."
        }
    }

    /// Surface `description` so `localizedDescription` shows the real message rather than the
    /// generic "The operation couldn't be completed." system fallback.
    public var errorDescription: String? { description }
}

extension DependencyValues {
    public var worktreeClient: WorktreeClient {
        get { self[WorktreeClient.self] }
        set { self[WorktreeClient.self] = newValue }
    }
}

/// Carries git's own stderr so the message is clear (e.g. "fatal: a branch named '…' already exists").
public struct GitError: Error, LocalizedError, CustomStringConvertible {
    public let arguments: [String]
    public let status: Int32
    public let stderr: String

    public var description: String {
        let detail = stderr.trimmingCharacters(in: .whitespacesAndNewlines)
        return "git \(arguments.joined(separator: " ")) failed (status \(status)): \(detail)"
    }

    /// Surface `description` so `localizedDescription` shows git's real stderr rather than the
    /// generic "The operation couldn't be completed." system fallback.
    public var errorDescription: String? { description }
}

private enum LiveGit {
    /// The base branch: the one `origin/HEAD` names, else the checked-out branch. What `compareURL`,
    /// `rebaseOntoBase`, `baseLag` and `fastForwardToBase` compare against.
    static func defaultBranch(in repo: URL) throws -> String {
        if let originBase = originDefaultBranch(in: repo) {
            return originBase
        }
        return try checkedOutBranch(in: repo)
    }

    /// The ref a new worktree is cut from, probing only the remote-tracking refs already present locally
    /// (no fetch). See ``worktreeStartPoint(base:hasOriginBase:baseContainsOriginBase:)``.
    static func worktreeStartPoint(in repo: URL) throws -> String {
        let originBase = originDefaultBranch(in: repo)
        let base = try originBase ?? checkedOutBranch(in: repo)
        let hasOriginBase = originBase != nil
            && succeeds(["-C", repo.path, "rev-parse", "--verify", "--quiet", "refs/remotes/origin/\(base)"])
        // Only meaningful when `origin/<base>` exists, so skip the probe otherwise.
        let baseContainsOriginBase = hasOriginBase
            && succeeds(["-C", repo.path, "merge-base", "--is-ancestor", "origin/\(base)", base])
        return Worktree.worktreeStartPoint(
            base: base, hasOriginBase: hasOriginBase, baseContainsOriginBase: baseContainsOriginBase
        )
    }

    /// The branch `origin/HEAD` names, or `nil` when there's no `origin` or no `origin/HEAD`.
    static func originDefaultBranch(in repo: URL) -> String? {
        let originHead = try? capture(["-C", repo.path, "symbolic-ref", "--short", "refs/remotes/origin/HEAD"])
        return originHead?.replacingOccurrences(of: "origin/", with: "")
    }

    /// The branch `repo`'s HEAD is on, for choosing a base branch. Throws on a detached HEAD
    /// (`symbolic-ref`), since there's no branch to cut from or compare against.
    static func checkedOutBranch(in repo: URL) throws -> String {
        try capture(["-C", repo.path, "symbolic-ref", "--short", "HEAD"])
    }

    /// The worktree's checked-out branch name, for acting on a Workflow's own branch. Returns `"HEAD"` on a
    /// detached HEAD (`rev-parse --abbrev-ref`) rather than throwing.
    static func currentBranch(in worktree: URL) throws -> String {
        try capture(["-C", worktree.path, "rev-parse", "--abbrev-ref", "HEAD"])
    }

    static func run(_ arguments: [String]) throws {
        _ = try capture(arguments)
    }

    /// Runs git and reports whether it exited zero, swallowing any error.
    static func succeeds(_ arguments: [String]) -> Bool {
        (try? run(arguments)) != nil
    }

    /// Returns git's trimmed stdout, throwing ``GitError`` on a non-zero exit.
    @discardableResult
    static func capture(_ arguments: [String]) throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
        process.arguments = arguments
        let stdout = Pipe()
        let stderr = Pipe()
        process.standardOutput = stdout
        process.standardError = stderr
        try process.run()
        let outData = stdout.fileHandleForReading.readDataToEndOfFile()
        let errData = stderr.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw GitError(
                arguments: arguments,
                status: process.terminationStatus,
                stderr: String(decoding: errData, as: UTF8.self)
            )
        }
        return String(decoding: outData, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

/// The user-facing explanation for a Phase blocked on a missing worktree — one wording shared by the
/// Execute and Validate surfaces, which differ only in the Phase they name.
public func missingWorktreeMessage(phase: String, worktree: URL) -> String {
    "This Workflow's git worktree is missing — expected at \(worktree.path). It may have been pruned or deleted outside Hercules. Recreating it isn't supported yet, so the \(phase) Phase can't run until it's restored."
}
