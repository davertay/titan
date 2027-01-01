import Agent
import Chat
import DAGGraphUI
import Dependencies
import Foundation
import IssueGraph
import Skills
import Observation
import SQLiteData
import Store
import Worktree

/// Drives the Execute Phase: a read-only dependency DAG of the Workflow's committed Issues plus a
/// sequential executor. It observes the Issue rows and runs each behind the scenes; its only chat is the
/// Open Session sheet, which continues one Issue's Session interactively once the run loop has stopped.
@MainActor
@Observable
public final class ExecuteModel {
    @ObservationIgnored
    @Fetch var issues: [IssueRow] = []

    @ObservationIgnored
    @Fetch var transcriptFailureReasons: [Int: String] = [:]

    @ObservationIgnored
    @Fetch var activityCounts: [Int: ActivityCounts] = [:]

    /// The shared once-a-second ticker in-progress cards' elapsed counts up on. One timer for the whole
    /// run, stopped when it ends — an idle window runs none.
    @ObservationIgnored
    private let ticker = TickClock()

    public var clock: Date { ticker.now }

    public var selectedID: Int?

    public private(set) var isRunning = false

    /// Boxed so the run can be cancelled off the MainActor — both Stop and the window's teardown
    /// (`cancelRun`) route here.
    @ObservationIgnored
    let runTask = LockIsolated<Task<Void, Never>?>(nil)

    /// The Issue Session open in the Open Session sheet, or `nil` when the sheet is down. Set by
    /// ``openSession(for:)`` and cleared by ``closeSession()``, so the engine lives exactly as long as
    /// the sheet.
    public private(set) var openSession: OpenSession?

    /// The Sessions some Turn is holding, from any surface (``AgentClient/busySessions``) — an Issue's
    /// Session can't be opened while one is.
    private var busySessionIDs: Set<Session.ID> = []

    @ObservationIgnored
    nonisolated(unsafe) private var busyObservation: Task<Void, Never>?

    /// Whether a Validate Persona is reviewing, handed over by the Workflow container. A Persona reads the
    /// worktree an Issue's sheet Turn would write to, so Open Session waits for every review to end.
    @ObservationIgnored
    public var isValidateReviewing: @MainActor () -> Bool = { false }

    @ObservationIgnored
    @Dependency(\.agentClient) private var agentClient

    @ObservationIgnored
    @Dependency(\.worktreeClient) private var worktreeClient

    @ObservationIgnored
    @Dependency(\.date.now) private var now

    @ObservationIgnored
    @Dependency(\.uuid) private var uuid

    @ObservationIgnored
    private let database: any DatabaseWriter

    @ObservationIgnored
    private let workflowID: UUID

    @ObservationIgnored
    private let skill: SkillResource

    @ObservationIgnored
    private let worktree: URL

    /// Root for the input bundle attached to each write agent — the completed Phases' Artifacts are
    /// recorded as paths under here, in the Workflow directory rather than the worktree.
    @ObservationIgnored
    private let workflowDirectory: URL

    /// Evaluated once when the window opens; `true` means the worktree was pruned or deleted outside
    /// Hercules, which blocks the Phase rather than falling back to the user's raw checkout.
    public let worktreeMissing: Bool

    public init(context: WorkflowContext) {
        self.workflowID = context.workflowID
        self.database = context.database
        self.worktree = context.worktree
        self.workflowDirectory = context.workflowDirectory
        self.skill = loadSkill(.implementIssue)
        worktreeMissing = !FileManager.default.fileExists(atPath: context.worktree.path)
        _issues = Fetch(
            wrappedValue: [],
            WorkflowIssuesRequest(workflowID: context.workflowID),
            animation: .default
        )
        _transcriptFailureReasons = Fetch(
            wrappedValue: [:],
            IssueFailureReasonsRequest(workflowID: context.workflowID),
            animation: .default
        )
        _activityCounts = Fetch(
            wrappedValue: [:],
            IssueActivityRequest(workflowID: context.workflowID),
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
        return missingWorktreeMessage(phase: "Execute", worktree: worktree)
    }

    public var isEmpty: Bool { issues.isEmpty }

    /// Re-reads the Issue rows from disk. The Allocate Phase writes Issues out-of-process through the
    /// create-issue MCP server (ADR 0006), and cross-process commits don't fire this `@Fetch`'s
    /// observation — so the view forces a reload when it appears rather than trusting the snapshot
    /// taken when the window opened.
    public func refresh() async {
        try? await $issues.load()
        try? await $transcriptFailureReasons.load()
        try? await $activityCounts.load()
    }

    /// The render-ready activity for one node. Returns `nil` for a node that has never run (no Session
    /// yet) so its card shows no footer.
    public func activity(for node: DAGNode) -> NodeActivity? {
        guard let counts = activityCounts[node.number] else { return nil }
        return NodeActivity(counts: counts, running: node.status == .inProgress, clock: clock)
    }

    /// The agent's own words on the failure when it left any, else the reason the run recorded — with
    /// one exception: a rate limit, where the agent's last words are whatever it was saying when the limit
    /// cut it off, and our account of why the run stopped is the more useful one. That account is
    /// recognised by the Issue's own recorded reason, the durable record of the halt, so it reads the same
    /// after a relaunch as the transcript projection does — and a fresh attempt clears it with every other
    /// failure reason, since a new run supersedes the verdict.
    public func failureReason(for issue: IssueRow) -> String? {
        if issue.failureReason == Self.rateLimitReason { return issue.failureReason }
        return transcriptFailureReasons[issue.number] ?? issue.failureReason
    }

    public var nodes: [DAGNode] { dagNodes(from: issues) }

    /// A dependency cycle or reference to an unknown Issue number; `nil` when the graph is a valid DAG.
    public var validationError: IssueGraph.ValidateError? {
        do {
            try IssueGraph.validate(nodes)
            return nil
        } catch let error as IssueGraph.ValidateError {
            return error
        } catch {
            return nil
        }
    }

    public var validationMessage: String? {
        switch validationError {
        case .cycle(let involving):
            let list = involving.map { "#\($0)" }.joined(separator: ", ")
            return "These Issues form a dependency cycle: \(list). Resolve it in the Allocate Phase before the graph can be laid out."
        case .unknownDependency(let node, let dep):
            return "Issue #\(node) depends on #\(dep), which doesn't exist. Fix the dependency in the Allocate Phase."
        case .none:
            return nil
        }
    }

    /// Empty when validation fails, so `layeredLayout` is never run on a cycle (which it isn't defined for).
    public var layoutNodes: [IssueGraph.LayoutNode] {
        guard validationError == nil else { return [] }
        return IssueGraph.layeredLayout(nodes)
    }

    public var nodesByNumber: [Int: DAGNode] {
        Dictionary(uniqueKeysWithValues: nodes.map { ($0.number, $0) })
    }

    public var selectedIssue: IssueRow? {
        guard let selectedID else { return nil }
        return issues.first { $0.number == selectedID }
    }

    /// The per-Workflow Store the runs are projected into, exposed read-only so the inspector can drive a
    /// diagnostic `TranscriptView` off it.
    public var transcriptDatabase: any DatabaseReader { database }

    public func transcriptSession(for issue: IssueRow) -> SessionRow? {
        try? database.session(forIssue: issue.number, workflowID: workflowID)
    }

    public func lastTurnAnswer(for issue: IssueRow) -> String? {
        guard
            issue.statusValue == .done,
            let session = transcriptSession(for: issue),
            let answer = try? database.latestTurnFinalAnswer(sessionID: session.id),
            !answer.isEmpty
        else { return nil }
        return answer
    }

    /// Whether `issue`'s Session can be opened in the Open Session sheet: the run loop is stopped, no
    /// Validate Persona is reviewing, and no Turn is holding the Session. An Issue without a Session has
    /// no Open Session at all.
    public func canOpenSession(for issue: IssueRow) -> Bool {
        guard !isRunning, !isValidateReviewing(), let row = transcriptSession(for: issue) else { return false }
        return !busySessionIDs.contains(Session.ID(rawValue: row.id))
    }

    /// Opens `issue`'s latest Session — the one View transcript shows — in the Open Session sheet, on an
    /// attended engine bound to it under the `implement-issue` Skill. The Workflow directory goes along as
    /// an extra directory, as the run's input bundle did, so the PRD and Design summary stay readable on
    /// the reconnected process without linking them from every message.
    ///
    /// A stale `in_progress` Issue is reconciled to `failed` first, as a run does on start: with the run
    /// loop stopped nothing is working it. A sheet Turn doesn't mark the Issue `in_progress`; its status
    /// is settled only once each Turn has ended (``settleAfterSessionTurn(_:)``).
    public func openSession(for issue: IssueRow) {
        guard openSession == nil, canOpenSession(for: issue),
              let row = transcriptSession(for: issue),
              let mode = AgentMode(rawValue: row.mode)
        else { return }
        try? database.reconcileStaleInProgressIssues(workflowID: workflowID, now: now)
        let session = Session(
            id: Session.ID(rawValue: row.id),
            worktree: URL(fileURLWithPath: row.worktreePath),
            mode: mode,
            kind: .execute,
            addDirs: [workflowDirectory]
        )
        let engine = withDependencies(from: self) {
            ChatEngine(session: session, workflowID: workflowID, skill: skill, attended: true, database: database)
        }
        let issueNumber = issue.number
        engine.onTurnEnd = { [weak self] in self?.settleAfterSessionTurn(issueNumber) }
        openSession = OpenSession(
            id: session.id, title: "Issue #\(issue.number) — \(issue.title)", engine: engine
        )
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

    /// Applies `runIssue`'s commit check once a sheet Turn has ended, however it ended: a `failed` Issue
    /// whose HEAD has moved past its baseline becomes `done`, its failure reason cleared — the user told
    /// the agent to commit what it had left uncommitted. A `done` Issue stays `done` whatever the Turn did,
    /// and a HEAD that can't be read leaves the status alone.
    ///
    /// When the flip leaves every Issue `done` the Phase completes here, as the run loop would, so fixing
    /// the last failure in the sheet unlocks Validate without a Run that would find nothing to do.
    func settleAfterSessionTurn(_ number: Int) {
        guard
            let issue = ((try? currentIssues()) ?? []).first(where: { $0.number == number }),
            issue.statusValue == .failed,
            let baseline = issue.baselineSHA, !baseline.isEmpty,
            let head = try? worktreeClient.headSHA(worktree),
            head != baseline
        else { return }
        try? database.setIssueStatus(workflowID: workflowID, number: number, to: .done, now: now)
        completePhaseIfAllDone()
    }

    /// The failed Issue the halt banner names and offers Retry on; `nil` while a run is in flight.
    public var haltingFailure: IssueRow? {
        guard !isRunning else { return nil }
        return issues
            .filter { $0.statusValue == .failed }
            .min { $0.number < $1.number }
    }

    public func selectNode(_ number: Int) {
        selectedID = selectedID == number ? nil : number
    }

    /// A sheet Turn writes to the same worktree the run loop does, so the two never run at once: Run and
    /// Retry wait until the sheet's Turn has wholly come down.
    public var canRun: Bool {
        !isRunning && !hasSessionTurnInFlight && validationError == nil && !isEmpty && !worktreeMissing
    }

    /// Whether the Phase has an agent running — the run loop, or a Turn in the Open Session sheet. What
    /// the Workflow toolbar's Stop is enabled on.
    public var isBusy: Bool {
        isRunning || openSession?.engine.isRunning == true
    }

    /// Whether the Phase still has an agent coming down — a stopped sheet Turn still unwinding included.
    /// What closing the window and quitting the app wait on.
    public var hasWorkInFlight: Bool {
        isRunning || hasSessionTurnInFlight
    }

    /// The Phase's part of the Workflow-level stop-all: cancels the run loop and stops the sheet's Turn,
    /// declining any question of it still waiting. No-op when idle.
    public func cancel() {
        cancelRun()
        openSession?.engine.cancel()
    }

    /// Whether a Turn in the Open Session sheet is in flight, a stopped one still unwinding included. It
    /// writes to the worktree, so the container hands this to Validate, whose Personas read it and whose
    /// pull request push rebases it.
    public var hasSessionTurnInFlight: Bool {
        openSession?.engine.hasTurnInFlight == true
    }

    public func start() {
        guard canRun else { return }
        isRunning = true
        ticker.start()
        let task = Task { [self] in
            await run()
            isRunning = false
            runTask.setValue(nil)
            ticker.stop()
        }
        runTask.setValue(task)
    }

    public func stop() {
        cancelRun()
    }

    /// `nonisolated` so the window's teardown can cancel from any isolation. Cancelling throws the Turn,
    /// which leaves the worked Issue `failed`.
    public nonisolated func cancelRun() {
        runTask.value?.cancel()
        ticker.stop()
    }

    /// Runs one Issue as a behind-the-scenes write agent and writes its status directly via the Store
    /// (no MCP, no presented chat). `done` needs both halves: the Turn ended cleanly *and* the branch
    /// carries a commit for the Issue. The clean ending is the completion signal — a thrown Turn is
    /// `failed` whatever the branch looks like, since the agent never got to say it was finished — and
    /// the commit is what stops a no-op, a blocked agent, or one that ended on a question from passing
    /// as done.
    ///
    /// The commit is measured against the Issue's `baselineSHA` — where its **first** attempt started —
    /// not against HEAD as this attempt found it. An attempt cut off after committing leaves work behind,
    /// and the attempt that follows correctly commits nothing; against a re-read HEAD that reads as a
    /// no-op, which is how a finished Issue used to end up `failed` with the agent's success message
    /// filed as its failure reason.
    public func runIssue(_ issue: IssueRow) async {
        let issueNumber = issue.number
        try? database.setIssueStatus(workflowID: workflowID, number: issueNumber, to: .inProgress, now: now)

        // The baseline this Issue's work must move off, established on the first attempt and read back on
        // every later one. If we can't establish it we can't verify the work, so fail closed rather than
        // fall through to `done`.
        let baseline: String
        do {
            let head = try worktreeClient.headSHA(worktree)
            baseline = try database.captureIssueBaseline(
                workflowID: workflowID, number: issueNumber, sha: head, now: now
            )
        } catch {
            failIssue(issueNumber, reason: verifyFailedReason(error))
            return
        }

        let session: Session
        do {
            session = try await agentClient.start(
                StartRequest(
                    prompt: prompt(for: issue),
                    worktree: worktree,
                    mode: .write,
                    inputs: inputArtifacts(),
                    database: database,
                    workflowID: workflowID,
                    kind: .execute,
                    issueNumber: issueNumber,
                    skill: skill
                )
            )
        } catch {
            // The agent can throw before any `turn` row exists (e.g. a missing agent command), so record
            // the reason on the Issue itself rather than relying on the transcript.
            if case AgentError.rateLimited = error {
                failIssue(issueNumber, reason: Self.rateLimitReason)
            } else {
                failIssue(issueNumber, reason: error.localizedDescription)
            }
            return
        }

        let after: String
        do {
            after = try worktreeClient.headSHA(worktree)
        } catch {
            failIssue(issueNumber, reason: verifyFailedReason(error))
            return
        }
        if after != baseline {
            try? database.setIssueStatus(workflowID: workflowID, number: issueNumber, to: .done, now: now)
        } else {
            failIssue(issueNumber, reason: noCommitReason(session: session))
        }
    }

    /// The prompt for one run of an Issue. The **first** run sends the Issue body unchanged; any
    /// **re-run** — detected purely by an existing execute Session for the Issue, as after a Retry —
    /// appends a note telling the fresh session to inspect the worktree and continue the possibly-partial
    /// work already on disk rather than starting over.
    private func prompt(for issue: IssueRow) -> String {
        let priorSession = (try? database.session(forIssue: issue.number, workflowID: workflowID)) ?? nil
        guard priorSession != nil else { return issue.body }
        return "\(issue.body)\n\n\(Self.rerunInterruptionNote)"
    }

    private static let rerunInterruptionNote = """
        A previous attempt at this issue was interrupted before it finished. It may have left partial, \
        uncommitted work in the worktree. Inspect the working tree first; continue from where it left off \
        rather than starting over, and commit when the work is complete.
        """

    private func failIssue(_ number: Int, reason: String) {
        try? database.setIssueStatus(
            workflowID: workflowID, number: number, to: .failed, failureReason: reason, now: now
        )
    }

    private func verifyFailedReason(_ error: any Error) -> String {
        "Couldn't verify the worktree advanced — reading HEAD failed: \(error.localizedDescription)"
    }

    /// What a rate limit reports. The run halts on it like any other failure, and the user retries once
    /// the limit clears. Recorded on the Issue, where it is also what `failureReason(for:)` recognises the
    /// halt by — so it is written in exactly one place.
    static let rateLimitReason = "Hit a rate limit — halted here. Retry once the limit clears."

    /// Why an Issue produced no commit: the agent's own parting words (the last Turn's final answer) when
    /// it left any — usually the clearest signal ("I'm blocked …") — else a default keyed to whether the
    /// worktree was left dirty. `isDirty` only sharpens the wording, so a git error there falls back to
    /// the clean-tree default rather than masking the real verdict.
    private func noCommitReason(session: Session) -> String {
        // `try?` flattens the helper's `String?` to a single optional, so one bind reaches the answer.
        if let answer = try? database.latestTurnFinalAnswer(sessionID: session.id.rawValue), !answer.isEmpty {
            return answer
        }
        let dirty = (try? worktreeClient.isDirty(worktree)) ?? false
        return dirty
            ? "The agent changed files but committed nothing — Execute requires each Issue's work to be committed."
            : "The agent produced no commit and made no changes."
    }

    /// Approves a HITL Proposed Issue (ADR 0007): `proposed` → `new`, so the next run picks it up in
    /// dependency order. A proposed Issue has no dependencies, so it's immediately ready. The observed
    /// rows recolour it from proposed to ready without a manual refresh.
    public func approve(_ number: Int) {
        try? database.approveIssue(workflowID: workflowID, number: number, now: now)
    }

    /// Denies a HITL Proposed Issue: soft-deletes it so it leaves the graph, clearing the selection it
    /// was occupying.
    public func deny(_ number: Int) {
        try? database.denyIssue(workflowID: workflowID, number: number, now: now)
        if selectedID == number { selectedID = nil }
    }

    /// Resets a `failed` Issue to `new` and immediately resumes the run from it. The run loop already
    /// starts at the lowest ready `new` Issue, so this both retries the failure and continues downstream.
    public func retry(_ number: Int) {
        guard canRun else { return }
        try? database.resetIssue(workflowID: workflowID, number: number, now: now)
        start()
    }

    /// Runs every ready Issue sequentially in dependency order. Reconciles stale `in_progress` Issues
    /// (left by a crash) back to `failed` first, and completes the Phase only once every Issue is `done`
    /// — a blocked branch must not falsely unlock Validate. Any failure, a rate limit included, halts the
    /// run with the Issue left `failed` for a manual Retry.
    public func run() async {
        try? database.reconcileStaleInProgressIssues(workflowID: workflowID, now: now)

        while let next = readyIssue() {
            await runIssue(next)
            if currentStatus(of: next.number) == .failed { return }
        }

        completePhaseIfAllDone()
    }

    private func completePhaseIfAllDone() {
        let remaining = (try? currentIssues()) ?? []
        if !remaining.isEmpty, remaining.allSatisfy({ $0.statusValue == .done }) {
            try? database.completePhase(workflowID: workflowID, kind: .execute, id: uuid(), now: now)
        }
    }

    /// Lowest-numbered `new` Issue whose every dependency is `done`. Read fresh from the database so it
    /// reflects the status `runIssue` just wrote, not the lazily-updated `issues` observation.
    private func readyIssue() -> IssueRow? {
        let issues = (try? currentIssues()) ?? []
        let done = Set(issues.filter { $0.statusValue == .done }.map(\.number))
        return issues
            .filter { $0.statusValue == .new }
            .filter { $0.dependencies.allSatisfy(done.contains) }
            .min { $0.number < $1.number }
    }

    /// The completed PRD and Design summary Artifacts as one input bundle — PRD first, then summary — so
    /// the `implement-issue` Skill's "read the design and PRD" step is satisfiable. Best-effort:
    /// attaches whichever Artifacts exist and skips any that are absent, so a missing one never fails,
    /// blocks, or warns. Returns `nil` when none exist.
    private func inputArtifacts() -> InputBundle? {
        let paths = [PhaseKind.prd, .design].compactMap { kind in
            try? database.completedArtifactPath(workflowID: workflowID, kind: kind)
        }
        guard !paths.isEmpty else { return nil }
        return InputBundle(
            root: workflowDirectory,
            relativePaths: paths.map { workflowRelativePath(of: $0, under: workflowDirectory) }
        )
    }

    /// Read straight from the database, not the lazily-updated `issues` projection, so the loop sees each
    /// status write the instant it lands.
    private func currentIssues() throws -> [IssueRow] {
        try database.read { db in try WorkflowIssuesRequest(workflowID: workflowID).fetch(db) }
    }

    private func currentStatus(of number: Int) -> IssueRow.Status? {
        ((try? currentIssues()) ?? []).first { $0.number == number }?.statusValue
    }
}
