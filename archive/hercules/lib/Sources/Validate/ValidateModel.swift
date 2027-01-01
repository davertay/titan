import Agent
import Chat
import DAGGraphUI
import Dependencies
import Foundation
import Observation
import PullRequests
import SQLiteData
import Store
import Worktree

/// Drives the Validate Phase: the behind-the-scenes review runner. The Validate analogue of Execute's
/// per-Issue runner, but reviews are concurrent and independent — each Persona runs a fresh read-only
/// `validate`-kind Session in the worktree and hands its Summary back through `submit_review`, never
/// through the Turn's final answer. The view recolours off the observed `review` rows; the Phase's only
/// chat is the Open Session sheet, which continues one Persona's Session interactively.
@MainActor
@Observable
public final class ValidateModel {
    @ObservationIgnored
    @Fetch var reviews: [ReviewRow] = []

    @ObservationIgnored
    @Fetch var issues: [IssueRow] = []

    @ObservationIgnored
    @Fetch var reviewActivity: [String: ActivityCounts] = [:]

    /// The shared once-a-second ticker behind the Persona cards' live elapsed. Started on each Persona
    /// run (a start while ticking just re-anchors) and stopped once every review has finished.
    @ObservationIgnored
    private let ticker = TickClock()

    public var clock: Date { ticker.now }

    public var selectedPersona: ReviewPersona?

    public var pullRequestConfirmation: String?

    public var pullRequestError: String?

    public var isOpeningPullRequest = false

    /// Whether the pull request can be opened from the app for this repository, checked when the Phase
    /// appears; `nil` until then. Anything but usable falls back to pushing and opening GitHub's compare
    /// page in the browser.
    public private(set) var repositoryCheck: RepositoryCheck?

    /// Whether a pull request is stored on the Workflow, after which the button only updates it.
    public private(set) var hasPullRequest = false

    /// The worktree's head commit and the commit recorded at the last push, read locally by
    /// ``refreshPushState()`` so the button knows whether there's anything new to push.
    private var headCommit: String?
    private var pushedCommit: String?

    @ObservationIgnored
    let runTasks = LockIsolated<[ReviewPersona: Task<Void, Never>]>([:])

    /// The Persona Session open in the Open Session sheet, or `nil` when the sheet is down. Set by
    /// ``openSession(for:)`` and cleared by ``closeSession()``, so the engine lives exactly as long as
    /// the sheet.
    public private(set) var openSession: OpenSession?

    /// The Sessions some Turn is holding, from any surface (``AgentClient/busySessions``) — a Persona's
    /// Session can't be opened while one is.
    private var busySessionIDs: Set<Session.ID> = []

    @ObservationIgnored
    nonisolated(unsafe) private var busyObservation: Task<Void, Never>?

    /// Whether an Execute Open Session Turn is in flight, handed over by the Workflow container. That Turn
    /// writes to the worktree the Personas read and the pull request push rebases, so Run/Re-run, Open
    /// Pull Request and Open Session all wait for it to come down.
    @ObservationIgnored
    public var isExecuteSessionTurnInFlight: @MainActor () -> Bool = { false }

    @ObservationIgnored
    @Dependency(\.agentClient) private var agentClient

    @ObservationIgnored
    @Dependency(\.date.now) private var now

    @ObservationIgnored
    @Dependency(\.worktreeClient) private var worktreeClient

    @ObservationIgnored
    @Dependency(\.pullRequestClient) private var pullRequestClient

    @ObservationIgnored
    @Dependency(\.uuid) private var uuid

    @ObservationIgnored
    private let database: any DatabaseWriter

    @ObservationIgnored
    private let workflowID: UUID

    @ObservationIgnored
    private let worktree: URL

    @ObservationIgnored
    private let workflowDirectory: URL

    public let worktreeMissing: Bool

    @ObservationIgnored
    private var didReconcile = false

    public init(context: WorkflowContext) {
        self.workflowID = context.workflowID
        self.database = context.database
        self.worktree = context.worktree
        self.workflowDirectory = context.workflowDirectory
        worktreeMissing = !FileManager.default.fileExists(atPath: context.worktree.path)
        _reviews = Fetch(
            wrappedValue: [],
            WorkflowReviewsRequest(workflowID: context.workflowID),
            animation: .default
        )
        _issues = Fetch(
            wrappedValue: [],
            WorkflowIssuesRequest(workflowID: context.workflowID),
            animation: .default
        )
        _reviewActivity = Fetch(
            wrappedValue: [:],
            ReviewActivityRequest(workflowID: context.workflowID),
            animation: .default
        )
        busyObservation = Task { [weak self, agentClient] in
            for await busy in agentClient.busySessions() {
                guard let self else { return }
                self.busySessionIDs = busy
            }
        }
    }

    deinit {
        busyObservation?.cancel()
    }

    public var worktreeMessage: String? {
        guard worktreeMissing else { return nil }
        return missingWorktreeMessage(phase: "Validate", worktree: worktree)
    }

    static let noSummaryReason =
        "The reviewer finished without handing back a Summary through submit_review."

    static let reviewPrompt =
        "Review the work on the current branch and hand back your Summary with submit_review as instructed."

    public func refresh() async {
        if !didReconcile {
            didReconcile = true
            try? database.reconcileStaleRunningReviews(workflowID: workflowID, now: now)
        }
        try? await $reviews.load()
        try? await $issues.load()
        try? await $reviewActivity.load()
        await refreshPushState()
    }

    /// Re-reads whether a pull request is stored, the commit recorded at the last push, and the worktree's
    /// head. Everything is local: no fetch, so a base branch that moved upstream goes unnoticed.
    public func refreshPushState() async {
        let workflow = try? storedWorkflow()
        hasPullRequest = workflow?.pullRequest != nil
        pushedCommit = workflow?.pushedCommit
        let client = worktreeClient
        let worktree = worktree
        headCommit = try? await Task.detached { try client.headSHA(worktree) }.value
    }

    public func activity(for persona: ReviewPersona) -> NodeActivity? {
        guard let counts = reviewActivity[persona.rawValue] else { return nil }
        let running = isRunning(persona) || status(for: persona) == .running
        return NodeActivity(counts: counts, running: running, clock: clock)
    }

    public func reviewRow(for persona: ReviewPersona) -> ReviewRow? {
        reviews.first { $0.kind == persona.rawValue }
    }

    public func status(for persona: ReviewPersona) -> ReviewStatus? {
        reviewRow(for: persona).flatMap { ReviewStatus(rawValue: $0.status) }
    }

    /// `runTasks` is lock-isolated for the nonisolated cancel, so its reads and writes are reported to
    /// Observation by hand — a view reading this, or Execute's Open Session through the container, updates
    /// as a review starts and ends.
    public func isRunning(_ persona: ReviewPersona) -> Bool {
        access(keyPath: \.runTasks)
        return runTasks.withValue { $0[persona] != nil }
    }

    /// Whether the Phase has an agent running — a Persona reviewing, or a Turn in the Open Session sheet.
    /// What the Workflow toolbar's Stop is enabled on.
    public var isBusy: Bool {
        isAnyReviewing || openSession?.engine.isRunning == true
    }

    /// Whether the Phase still has an agent coming down — a stopped sheet Turn still unwinding included.
    /// What closing the window and quitting the app wait on.
    public var hasWorkInFlight: Bool {
        isAnyReviewing || openSession?.engine.hasTurnInFlight == true
    }

    /// Whether any Persona is reviewing. The container hands this to Execute, whose sheet Turns would
    /// write to the worktree the reviews read.
    public var isAnyReviewing: Bool {
        access(keyPath: \.runTasks)
        return runTasks.withValue { !$0.isEmpty }
    }

    public func canRun(_ persona: ReviewPersona) -> Bool {
        !worktreeMissing && !isRunning(persona) && !isExecuteSessionTurnInFlight()
    }

    public var selectedReview: ReviewRow? {
        guard let selectedPersona else { return nil }
        return reviewRow(for: selectedPersona)
    }

    /// The per-Workflow Store the reviewer runs are projected into, exposed read-only so the inspector can
    /// drive a diagnostic `TranscriptView` off it.
    public var transcriptDatabase: any DatabaseReader { database }

    /// The Session `persona`'s latest review ran in — the one View transcript shows — or `nil` when it
    /// has never run, or its run failed before the Session was recorded.
    public func reviewSession(for persona: ReviewPersona) -> SessionRow? {
        guard let sessionID = reviewRow(for: persona)?.sessionID else { return nil }
        return try? database.read { db in
            try SessionRow
                .where { $0.id.eq(sessionID) }
                .where { !$0.isDeleted }
                .fetchOne(db)
        }
    }

    /// Whether `persona`'s Session can be opened in the Open Session sheet: it isn't reviewing, no Execute
    /// sheet Turn is writing to the worktree, and no Turn is holding its Session. Other Personas may be
    /// reviewing meanwhile — their Sessions are their own, and every one is read-only. A Persona without a
    /// Session has no Open Session at all.
    public func canOpenSession(for persona: ReviewPersona) -> Bool {
        guard !worktreeMissing, !isRunning(persona), !isExecuteSessionTurnInFlight(),
              let row = reviewSession(for: persona)
        else { return false }
        return !busySessionIDs.contains(Session.ID(rawValue: row.id))
    }

    /// Opens `persona`'s latest Session in the Open Session sheet, on an attended engine bound to it under
    /// the Persona's Skill. Its `readOnly` mode is pinned on the Session, so the agent can't edit the
    /// worktree.
    ///
    /// `propose_issue` stays served, as for the Session's whole life, so a proposal from the sheet lands a
    /// Proposed Issue like any other. `submit_review` is served too but refused: the Store writes a
    /// Summary only onto a review still `running`, so a sheet Turn never changes the review row. Re-run is
    /// the way to a fresh Summary.
    public func openSession(for persona: ReviewPersona) {
        guard openSession == nil, canOpenSession(for: persona),
              let row = reviewSession(for: persona),
              let mode = AgentMode(rawValue: row.mode)
        else { return }
        let session = Session(
            id: Session.ID(rawValue: row.id),
            worktree: URL(fileURLWithPath: row.worktreePath),
            mode: mode,
            kind: .validate
        )
        let engine = withDependencies(from: self) {
            ChatEngine(
                session: session, workflowID: workflowID, skill: persona.skillResource, attended: true,
                database: database
            )
        }
        openSession = OpenSession(id: session.id, title: "\(persona.title) review", engine: engine)
    }

    /// Dismisses the Open Session sheet and closes its Session's agent process, which an attended Turn
    /// leaves running. Refused while a Turn is in flight: the sheet's dismissals are disabled then, since
    /// a question card taken off the screen would leave its Turn blocked with nobody to answer it.
    public func closeSession() {
        guard let openSession, !openSession.engine.hasTurnInFlight else { return }
        self.openSession = nil
        let sessionID = openSession.id
        Task { [agentClient] in await agentClient.closeSession(sessionID) }
    }

    public func selectNode(_ persona: ReviewPersona) {
        selectedPersona = selectedPersona == persona ? nil : persona
    }

    public func run(_ persona: ReviewPersona) {
        guard canRun(persona) else { return }
        ticker.start()
        let task = Task { [self] in
            await review(persona)
            withMutation(keyPath: \.runTasks) { runTasks.withValue { $0[persona] = nil } }
            stopClockIfIdle()
        }
        withMutation(keyPath: \.runTasks) { runTasks.withValue { $0[persona] = task } }
    }

    private func stopClockIfIdle() {
        guard !isAnyReviewing else { return }
        ticker.stop()
    }

    func review(_ persona: ReviewPersona) async {
        let kind = persona.rawValue
        // Forward-link the Session before the run starts (not after), so `ReviewActivityRequest` can map
        // the streaming Turn back to this Persona and the card's activity updates live.
        let sessionID = uuid()
        try? database.upsertReview(workflowID: workflowID, kind: kind, to: .running, now: now)
        try? database.setReviewSession(workflowID: workflowID, kind: kind, sessionID: sessionID, now: now)
        do {
            let resource = persona.skillResource
            _ = try await agentClient.start(
                StartRequest(
                    prompt: Self.reviewPrompt,
                    worktree: worktree,
                    mode: .readOnly,
                    database: database,
                    workflowID: workflowID,
                    kind: .validate,
                    sessionID: sessionID,
                    skill: resource
                )
            )
            // `submit_review` wrote the Summary onto the row during the Turn (the `running` upsert above
            // cleared any earlier run's); a Turn that ended without calling it has no findings to show,
            // whatever its final message says.
            if let summary = try database.reviewSummary(workflowID: workflowID, kind: kind) {
                try? database.upsertReview(
                    workflowID: workflowID, kind: kind, to: .reviewed, summary: summary, now: now
                )
            } else {
                try? database.upsertReview(
                    workflowID: workflowID, kind: kind, to: .failed,
                    failureReason: Self.noSummaryReason, now: now
                )
            }
        } catch {
            let reason = Task.isCancelled
                ? "Interrupted — the run was stopped or the app quit while this review was running."
                : error.localizedDescription
            try? database.upsertReview(
                workflowID: workflowID, kind: kind, to: .failed, failureReason: reason, now: now
            )
        }
    }

    public var canOpenPullRequest: Bool {
        !hasWorkInFlight && !isExecuteSessionTurnInFlight() && !isOpeningPullRequest
            && !issues.isEmpty && issues.allSatisfy { $0.statusValue == .done }
            && (!hasPullRequest || hasUnpushedCommits)
    }

    /// Whether the branch has commits the last push didn't carry: its head differs from the commit
    /// recorded then. A pull request adopted before the app ever pushed has nothing recorded, so counts.
    var hasUnpushedCommits: Bool {
        pushedCommit == nil || headCommit != pushedCommit
    }

    public var pullRequestButtonTitle: String {
        hasPullRequest ? "Update pull request" : "Open Pull Request"
    }

    public var pullRequestButtonHelp: String {
        if isOpeningPullRequest {
            "Updating branch and pushing…"
        } else if hasPullRequest {
            "Rebase onto the base branch and push to the pull request — enabled once there's a new commit to push"
        } else {
            "Push the branch and open a GitHub pull request — enabled once every Issue is done"
        }
    }

    /// Why the pull request can't be opened from the app for this repository, once the check has found
    /// that it can't; the header warns with it.
    public var repositoryProblem: String? {
        repositoryCheck?.problem
    }

    /// Checks whether the pull request can be opened from the app for this repository. When it can and
    /// no pull request is stored yet, looks once for one already open from the branch — made in the
    /// browser while the check was failing, say — and adopts it as if the app had opened it.
    public func checkRepository() async {
        guard !worktreeMissing else { return }
        let check = await pullRequestClient.checkRepository(worktree)
        repositoryCheck = check
        guard check.isUsable, (try? storedPullRequest() == nil) == true,
              let pullRequest = try? await pullRequestClient.findPullRequest(worktree)
        else { return }
        try? database.setPullRequest(
            workflowID: workflowID, number: pullRequest.number, url: pullRequest.url, now: now
        )
        await refreshPushState()
    }

    /// Checks again when the last check found the repository not usable, so coming back from fixing the
    /// GitHub settings clears the warning and adopts a pull request made in the meantime.
    public func recheckRepositoryIfNotUsable() async {
        guard let repositoryCheck, !repositoryCheck.isUsable else { return }
        await checkRepository()
    }

    /// Brings the branch up to date with the base and pushes it, then opens the pull request: through the
    /// forge when ``repositoryCheck`` found it usable, storing the pull request on the Workflow, and
    /// otherwise by returning GitHub's compare URL for the caller to open in the browser. Once a pull
    /// request is stored, pushing is all it does. Every push records the commit it left the
    /// remote-tracking ref at. The first push renames the branch from `<prefix>/<short-id>` to
    /// `<prefix>/<slug>` before anything else.
    public func openPullRequest() async -> URL? {
        guard !isOpeningPullRequest else { return nil }
        isOpeningPullRequest = true
        defer { isOpeningPullRequest = false }
        pullRequestError = nil
        let url = await pushAndOpenPullRequest()
        await refreshPushState()
        return url
    }

    private func pushAndOpenPullRequest() async -> URL? {
        let client = worktreeClient
        let worktree = worktree
        do {
            let rename = try branchRename()
            let pushed = try await Task.detached {
                if let rename {
                    try Self.renameBranch(rename, worktree: worktree, client: client)
                }
                try client.rebaseOntoBase(worktree: worktree)
                try client.push(worktree: worktree)
                return try client.remoteTrackingSHA(worktree)
            }.value
            try database.setPushedCommit(workflowID: workflowID, sha: pushed, now: now)
            if try storedPullRequest() != nil {
                pullRequestConfirmation = "Branch pushed — pull request updated"
                return nil
            }
            guard repositoryCheck?.isUsable == true else {
                let url = try await Task.detached { try client.compareURL(worktree: worktree) }.value
                pullRequestConfirmation = "Branch pushed — finish on GitHub"
                return url
            }
            let template = try pullRequestTemplate()
            let pullRequest = try await pullRequestClient.createPullRequest(worktree, template.title, template.body)
            try database.setPullRequest(
                workflowID: workflowID, number: pullRequest.number, url: pullRequest.url, now: now
            )
            pullRequestConfirmation = "Pull request #\(pullRequest.number) opened"
            return nil
        } catch {
            pullRequestError = error.localizedDescription
            return nil
        }
    }

    /// A rename of the worktree's branch from the `<prefix>/<short-id>` it was created on to the name the
    /// Workflow's slug gives it.
    struct BranchRename: Sendable {
        var from: String
        var to: String
    }

    /// The rename the push should make first: only before the branch has ever been pushed, and only when
    /// the slug, or failing that the title, gives it a name.
    private func branchRename() throws -> BranchRename? {
        guard let workflow = try storedWorkflow(), !workflow.isBranchPushed,
              let branch = workflow.sluggedBranch
        else { return nil }
        return BranchRename(from: workflow.createdBranch, to: branch)
    }

    /// Renames the worktree's branch, unless the user switched or renamed it by hand. A branch that
    /// already has the new name, locally or on `origin`, blocks the push rather than being overwritten by
    /// its `--force-with-lease`.
    private nonisolated static func renameBranch(
        _ rename: BranchRename, worktree: URL, client: WorktreeClient
    ) throws {
        guard try client.currentBranch(worktree) == rename.from else { return }
        if try client.branchExists(worktree, rename.to) {
            throw WorktreeError.branchExists(rename.to)
        }
        try client.renameBranch(worktree, rename.to)
    }

    private func storedPullRequest() throws -> URL? {
        try storedWorkflow()?.pullRequest
    }

    private func storedWorkflow() throws -> WorkflowRow? {
        try database.read { db in
            try WorkflowRow.where { $0.id.eq(workflowID) }.fetchOne(db)
        }
    }

    /// The pull request's title and body, from the Workflow's title, the PRD or Design summary, the Issues,
    /// and the reviewers' Summaries.
    func pullRequestTemplate() throws -> PullRequestTemplate {
        let workflow = try storedWorkflow()
        let designSummary = try database.completedArtifactPath(workflowID: workflowID, kind: .design)
            .flatMap { try? String(contentsOfFile: $0, encoding: .utf8) }
        return PullRequestTemplate(
            prd: try? String(contentsOf: workflowPRDURL(in: workflowDirectory), encoding: .utf8),
            designSummary: designSummary,
            workflowTitle: workflow?.title ?? "",
            repoName: Self.repoName(of: workflow),
            issueTitles: issues.map(\.title),
            reviews: ReviewPersona.allCases.compactMap { persona in
                guard status(for: persona) == .reviewed, let summary = reviewRow(for: persona)?.summary else {
                    return nil
                }
                return PullRequestTemplate.Review(title: persona.title, summary: summary)
            }
        )
    }

    /// The name of the Workflow's repository folder.
    private static func repoName(of workflow: WorkflowRow?) -> String {
        let repoPath = workflow?.repoPath ?? ""
        return repoPath.isEmpty ? "Workflow" : URL(fileURLWithPath: repoPath).lastPathComponent
    }

    public func dismissPullRequestConfirmation() {
        pullRequestConfirmation = nil
    }

    /// The Phase's part of the Workflow-level stop-all: cancels every in-flight Persona and stops the
    /// sheet's Turn, declining any question of it still waiting. No-op when idle.
    public func cancelAll() {
        cancelReviews()
        openSession?.engine.cancel()
    }

    /// Cancels every in-flight Persona. `nonisolated` so the container's deinitializer can backstop it.
    public nonisolated func cancelReviews() {
        runTasks.withValue { tasks in
            for task in tasks.values { task.cancel() }
        }
        ticker.stop()
    }
}
