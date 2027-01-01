import Agent
import Allocate
import Design
import Dependencies
import Execute
import Foundation
import Observation
import PullRequests
import SQLiteData
import Store
import Validate
import Worktree

@MainActor
@Observable
public final class WorkflowContainerModel {
    public let id: UUID
    public let directory: URL
    public let repoPath: String

    /// The per-Workflow Store, opened once for the window's lifetime so the Phases can observe it.
    @ObservationIgnored
    let database: (any DatabaseWriter)?

    /// The four Phase models, built once the Store opens. `nil` if the Store could not be opened.
    @ObservationIgnored
    public let designModel: DesignModel?

    @ObservationIgnored
    public let allocateModel: AllocateModel?

    @ObservationIgnored
    public let executeModel: ExecuteModel?

    @ObservationIgnored
    public let validateModel: ValidateModel?

    /// Gates the sidebar: a Phase unlocks once the Phase before it appears here, so completing one
    /// re-fires this observation and unlocks the next without any manual refresh.
    @ObservationIgnored
    @Fetch var completedPhases: [PhaseRow] = []

    /// The Workflow's own row, observed so an edit to its `title` flows live to the window title bar,
    /// the sidebar, and the settings sheet, and a newly opened pull request to the header.
    @ObservationIgnored
    @Fetch var workflowRow: WorkflowRow?

    /// Set when ``destroy()`` removed the Workflow but a git cleanup step failed — the view surfaces it as
    /// a brief non-blocking notice before closing the window.
    public var cleanupNotice: String?

    /// Where the pull request stands, for the header's icon: fetched live by ``pollPullRequestStatus()``
    /// and never stored. `nil` until the first fetch answers, and after one fails.
    var pullRequestStatus: PullRequestStatus?

    /// The launcher's open-window registry, if this window was opened from the app. The model registers its
    /// id on construction and unregisters on teardown so the launcher can tell which Workflows are open.
    @ObservationIgnored
    private let registry: OpenWorkflowRegistry?

    @ObservationIgnored
    @Dependency(\.agentClient) private var agentClient

    @ObservationIgnored
    @Dependency(\.pullRequestClient) private var pullRequestClient

    @ObservationIgnored
    @Dependency(\.continuousClock) private var clock

    @ObservationIgnored
    @Dependency(\.worktreeClient) private var worktreeClient

    /// How long the header's status waits between fetches while the pull request is open.
    static let pullRequestStatusInterval: Duration = .seconds(60)

    public init(data: WorkflowWindowData, registry: OpenWorkflowRegistry? = nil) {
        id = data.id
        directory = data.directory
        repoPath = data.repoPath
        self.registry = registry

        // The worktree path is a pure convention derived from the directory, so a state-restored reopen
        // recomputes it and reads the already-existing on-disk worktree without re-creating it.
        let worktree = workflowWorktree(in: data.directory)

        let database = try? openWorkflowDatabase(at: data.directory)
        self.database = database
        if let database {
            let context = WorkflowContext(
                workflowID: data.id,
                database: database,
                worktree: worktree,
                workflowDirectory: data.directory
            )
            // Scope `defaultDatabase` so the models' fetches observe this Workflow's Store. Every Workflow
            // runs the same four Phases (Design → Allocate → Execute → Validate), so all four models are
            // built unconditionally.
            let (design, allocate, execute, validate, phases, row): (DesignModel, AllocateModel, ExecuteModel, ValidateModel, Fetch<[PhaseRow]>, Fetch<WorkflowRow?>) = withDependencies {
                $0.defaultDatabase = database
            } operation: {
                let design = DesignModel(context: context)
                let allocate = AllocateModel(context: context)
                let execute = ExecuteModel(context: context)
                let validate = ValidateModel(context: context)
                let phases = Fetch(
                    wrappedValue: [],
                    CompletedPhasesRequest(workflowID: data.id),
                    animation: .default
                )
                let row = Fetch(
                    wrappedValue: nil,
                    WorkflowRowRequest(workflowID: data.id),
                    animation: .default
                )
                return (design, allocate, execute, validate, phases, row)
            }
            // An Execute sheet Turn writes to the one shared worktree that the Personas read and the pull
            // request push rebases, so the writer and its readers exclude each other. Neither Phase knows
            // about the other; each is handed the other's state here. A Validate sheet Turn is read-only
            // and blocks nothing in Execute.
            execute.isValidateReviewing = { [weak validate] in validate?.isAnyReviewing == true }
            validate.isExecuteSessionTurnInFlight = { [weak execute] in execute?.hasSessionTurnInFlight == true }
            designModel = design
            allocateModel = allocate
            executeModel = execute
            validateModel = validate
            _completedPhases = phases
            _workflowRow = row
        } else {
            designModel = nil
            allocateModel = nil
            executeModel = nil
            validateModel = nil
            _completedPhases = Fetch(wrappedValue: [])
            _workflowRow = Fetch(wrappedValue: nil)
        }

        // Last, because the model hands *itself* over: the launcher wants to know this window is open, and
        // quitting wants something it can bring down. Neither can be given half a model.
        registry?.registerOnOpen(data.id, model: self)
    }

    /// Unregisters the window and backstops its two behind-the-scenes Phases. A closing window runs
    /// ``stopAll()`` first and a quit shuts every Workflow down before it goes, so by here there is
    /// normally nothing left to cancel. Both cancels are `nonisolated` and no-ops when idle, so they're
    /// safe from the deinitializer.
    deinit {
        executeModel?.cancelRun()
        validateModel?.cancelReviews()
        registry?.unregisterOnTeardown(id)
    }

    /// `true` while any one of the four Phases' agents is running — the chat Phases (Design/Allocate)
    /// mid-Turn, the Execute run loop in flight, any Validate Persona reviewing, or either Phase's Open
    /// Session Turn in flight. The single aggregate the toolbar consumes: ``isIdle`` gates Destroy, and
    /// this gates Stop.
    public var isRunning: Bool {
        designModel?.isBusy == true
            || allocateModel?.isBusy == true
            || executeModel?.isBusy == true
            || validateModel?.isBusy == true
    }

    /// The whole Workflow is quiescent — none of the four Phases' agents are running.
    public var isIdle: Bool { !isRunning }

    /// Whether any Phase still has an agent coming down — a Turn already stopped and unwinding included.
    ///
    /// ``isRunning`` cannot answer this: the chat Phases clear it the moment Stop is pressed, so the UI
    /// reflects the stop while the Turn behind it is still ending. Closing the window and quitting the app
    /// wait on this one instead, because waiting on ``isRunning`` would be taking the UI's word for it and
    /// leaving the Harness to be orphaned a moment later.
    public var hasWorkInFlight: Bool {
        designModel?.hasWorkInFlight == true
            || allocateModel?.hasWorkInFlight == true
            || executeModel?.hasWorkInFlight == true
            || validateModel?.hasWorkInFlight == true
    }

    /// Stops every running agent across all four Phases in one call — the Workflow-level "stop
    /// everything". The two chat Phases cancel their in-flight Turn, Execute cancels its run loop (which
    /// leaves the in-flight Issue `failed`), Validate cancels every in-flight Persona, and both stop any
    /// Open Session Turn. Each cancel is a no-op when its Phase is idle, so this is safe to call at any
    /// time.
    ///
    /// A chat Phase blocked on a question declines it on the way down, which is the same thing the card's
    /// own Cancel does and leaves the agent in the same place: the user should not have to work out which
    /// of the two controls they pressed. Only the blast radius differs — Cancel touches one Session's
    /// Turn, this also takes down the Execute run loop and every Validate Persona. The declines happen in
    /// this one synchronous pass and none of them waits on another, so two Sessions blocked at once are
    /// resolved together against the single grace they share rather than one after the other.
    public func stopAll() {
        designModel?.cancel()
        allocateModel?.cancel()
        executeModel?.cancel()
        validateModel?.cancelAll()
    }

    /// What closing the window does to its agents: ``stopAll()``, then the Workflow's agent processes are
    /// closed. A Chat keeps its process between Turns, and with the window gone nobody is left to send it
    /// one; a process whose Turn is still coming down closes once it has. Reopening the window and sending
    /// again reconnects.
    public func closeWindow() {
        stopAll()
        let workflowID = id
        Task { [agentClient] in await agentClient.closeWorkflow(workflowID) }
    }

    /// Tears down the Workflow via ``deleteWorkflow(data:root:)``. Folder removal is the operation of
    /// record, so the Workflow always disappears; the caller should close the window afterwards. Returns
    /// `true` on a fully clean teardown. On a git-step failure it sets ``cleanupNotice`` and returns
    /// `false` so the caller can surface the notice before closing — the removal is still treated as done.
    @discardableResult
    public func destroy() -> Bool {
        let root = directory.deletingLastPathComponent()
        let data = WorkflowWindowData(id: id, directory: directory, repoPath: repoPath)
        let result = deleteWorkflow(data: data, root: root)
        guard result.didGitCleanupSucceed else {
            cleanupNotice = "Workflow removed, but its git branch or worktree may need manual cleanup."
            return false
        }
        return true
    }

    public func isUnlocked(_ phase: Phase) -> Bool {
        guard let predecessor = phase.predecessor else { return true }
        return completedPhases.contains { $0.kind == predecessor.kind.rawValue }
    }

    /// The window/sidebar title: the repo name prefix plus the user-editable title.
    var title: String {
        workflowWindowDisplayTitle(repoPath: repoPath, title: rawTitle)
    }

    /// The user-editable title alone (without the repo prefix), as stored. Empty means unnamed.
    var rawTitle: String {
        workflowRow?.title ?? ""
    }

    /// The part of the branch name after ``branchPrefix``, as stored. Empty means no slug.
    var rawSlug: String {
        workflowRow?.slug ?? ""
    }

    /// The prefix of the Workflow's branch names, recorded when it was created.
    var branchPrefix: String {
        workflowRow?.branchPrefix ?? defaultBranchPrefix
    }

    /// Whether the slug can no longer change: the branch has been pushed, which a stored pushed commit or
    /// pull request records.
    var isSlugLocked: Bool {
        workflowRow?.isBranchPushed ?? false
    }

    /// The worktree's checked-out branch, read from git. Falls back to the branch the Workflow was created
    /// on when git can't say.
    func liveBranchName() -> String {
        (try? worktreeClient.currentBranch(workflowWorktree(in: directory))) ?? originalBranch(for: id, prefix: branchPrefix)
    }

    /// The pull request Validate opened for the Workflow's branch, shown in the header on every Phase.
    var pullRequestURL: URL? {
        workflowRow?.pullRequest
    }

    /// The commit the last push left the branch's remote-tracking ref at. The header keys its status
    /// polling on it, so an "Update pull request" push refreshes the status at once.
    var pushedCommit: String? {
        workflowRow?.pushedCommit
    }

    /// Fetches the pull request's status now, then every ``pullRequestStatusInterval`` until the pull
    /// request is merged or closed or the caller cancels. The view runs it only while the window is
    /// visible. Once the status is final nothing more is fetched, not even on a fresh start.
    func pollPullRequestStatus() async {
        while let url = pullRequestURL, pullRequestStatus?.isFinal != true {
            let status = try? await pullRequestClient.status(url)
            // A poll cancelled mid-fetch is being replaced, and the replacement fetches for itself.
            guard !Task.isCancelled else { return }
            pullRequestStatus = status
            guard status?.isFinal != true else { return }
            do { try await clock.sleep(for: Self.pullRequestStatusInterval) } catch { return }
        }
    }

    /// What the header warns on Validate before a pull request is stored, when Validate's check found it
    /// can't be opened from the app: why not. `nil` on every other Phase, and once a pull request is
    /// stored.
    func pullRequestWarning(phase: Phase?) -> String? {
        guard phase == .validate, pullRequestURL == nil else { return nil }
        return validateModel?.repositoryProblem
    }

    func subtitle(phase: Phase?) -> String {
        workflowWindowDisplaySubtitle(repoPath: repoPath, phase: phase)
    }

    /// Persists a new user-editable title alone, bumping `updatedAt`.
    public func updateTitle(_ newTitle: String) {
        updateRow { $0.title = Self.storedTitle(newTitle) }
    }

    /// Persists a new slug, run through ``slugify(_:)``, bumping `updatedAt`.
    public func updateSlug(_ newSlug: String) {
        updateRow { $0.slug = slugify(newSlug) }
    }

    /// Persists a title and slug as entered in Workflow Settings or the "Name this Workflow" sheet, in one
    /// write: the title always, the slug only while it isn't locked, so a pushed branch's slug never moves.
    func updateName(title: String, slug: String) {
        let writesSlug = !isSlugLocked
        updateRow {
            $0.title = Self.storedTitle(title)
            if writesSlug {
                $0.slug = slugify(slug)
            }
        }
    }

    /// The name the Design agent suggested, for the "Name this Workflow" sheet. `nil` when there's nothing
    /// to offer, including a suggestion the Workflow is already called.
    var nameSuggestion: WorkflowNameSuggestion? {
        designModel?.nameSuggestion
    }

    /// Saves the "Name this Workflow" sheet's title and slug through ``updateName(title:slug:)``, as
    /// Workflow Settings' Done does, and puts the suggestion away.
    func useNameSuggestion(title: String, slug: String) {
        updateName(title: title, slug: slug)
        designModel?.dismissNameSuggestion()
    }

    /// Declines the suggested name, leaving the stored one as it is.
    func keepCurrentName() {
        designModel?.dismissNameSuggestion()
    }

    /// Applies one mutation to this Workflow's row and bumps `updatedAt` with it. The only place the row
    /// is written from, so a new setting is one more assignment rather than one more copy of this.
    private func updateRow(_ mutation: (inout Updates<WorkflowRow>) -> Void) {
        @Dependency(\.date.now) var now
        guard let database else { return }
        let workflowID = id
        try? database.write { db in
            try WorkflowRow
                .where { $0.id.eq(workflowID) }
                .update {
                    mutation(&$0)
                    $0.updatedAt = now
                }
                .execute(db)
        }
    }

    /// A title as entered, as it is stored: trimmed, so surrounding whitespace can't reach the row.
    private static func storedTitle(_ title: String) -> String {
        title.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

struct CompletedPhasesRequest: FetchKeyRequest {
    let workflowID: UUID

    func fetch(_ db: Database) throws -> [PhaseRow] {
        try PhaseRow
            .where { $0.workflowID.eq(workflowID) }
            .where { $0.status.eq(PhaseRow.completeStatus) }
            .where { !$0.isDeleted }
            .fetchAll(db)
    }
}

struct WorkflowRowRequest: FetchKeyRequest {
    let workflowID: UUID

    func fetch(_ db: Database) throws -> WorkflowRow? {
        try WorkflowRow
            .where { $0.id.eq(workflowID) }
            .where { !$0.isDeleted }
            .fetchOne(db)
    }
}
