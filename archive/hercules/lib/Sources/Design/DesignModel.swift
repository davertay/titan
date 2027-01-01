import Agent
import Chat
import Dependencies
import Foundation
import Skills
import Observation
import SQLiteData
import Store
import Worktree

/// Whether Design's stale-worktree banner is up, and what it reports.
enum BaseFreshness: Equatable {
    case hidden
    case behind(BaseLag)
    /// Update was pressed and the fast-forward is running.
    case updating(BaseLag)
    /// The fast-forward failed with git's `message`; Update retries it.
    case failed(BaseLag, message: String)
}

/// Drives the Design Phase: a `ChatEngine` conversation plus orchestration to generate the summary
/// Artifact and record the Phase complete.
@MainActor
@Observable
public final class DesignModel {
    let engine: ChatEngine

    @ObservationIgnored
    @Dependency(\.uuid) private var uuid

    @ObservationIgnored
    @Dependency(\.date.now) private var now

    @ObservationIgnored
    @Dependency(\.worktreeClient) private var worktreeClient

    @ObservationIgnored
    private let database: any DatabaseWriter

    @ObservationIgnored
    private let worktree: URL

    @ObservationIgnored
    private let workflowID: UUID

    /// The Design summary Artifact is written beneath this at `phases/design/summary.md`.
    @ObservationIgnored
    private let workflowDirectory: URL

    @ObservationIgnored
    private let skill: SkillResource

    @ObservationIgnored
    var runTask: Task<Void, Never>?

    @ObservationIgnored
    @Fetch var designPhase: PhaseRow?

    /// The name the Design agent suggested at the end of the last summary Turn, waiting for the user to use
    /// or decline it in the "Name this Workflow" sheet. `nil` when it suggested nothing, or nothing the
    /// Workflow isn't already called. Never persisted: once dismissed, or the window closed, it's gone, and
    /// the name can still be changed in Workflow Settings.
    public internal(set) var nameSuggestion: WorkflowNameSuggestion?

    /// The stale-worktree banner shown at Intake. Send is held while it's up, so the user deals with it
    /// before the grill starts against old code. In memory only: a dismissal lasts for this window.
    private(set) var baseFreshness = BaseFreshness.hidden {
        didSet { engine.sendHold = baseFreshness != .hidden }
    }

    /// The saved Design summary, read from the completed Design Phase row, so its banner stays up through
    /// follow-up Turns, relaunches and regenerations.
    public var summarySavedURL: URL? {
        designPhase?.artifactPath.map { URL(fileURLWithPath: $0) }
    }

    /// The Workflow's current name, read from its row — for titling the Design summary's viewer window.
    public func workflowName() -> String {
        database.workflowDisplayTitle(workflowID: workflowID)
    }

    public init(context: WorkflowContext) {
        self.workflowID = context.workflowID
        self.workflowDirectory = context.workflowDirectory
        self.database = context.database
        self.worktree = context.worktree
        self.skill = loadSkill(.grillMe)
        self.engine = ChatEngine(
            worktree: context.worktree,
            mode: .readOnly,
            workflowID: context.workflowID,
            kind: .design,
            skill: skill,
            database: context.database
        )
        _designPhase = Fetch(
            wrappedValue: nil,
            CompletedPhaseRequest(workflowID: context.workflowID, kind: .design),
            animation: .default
        )
    }

    public var isIntake: Bool { engine.isIntake }

    /// Whether this Phase's chat agent is mid-Turn — the Design contribution to the Workflow's aggregate
    /// running state. A thin reflection of the engine's run flag.
    public var isBusy: Bool { engine.isRunning }

    /// Whether this Phase still has a Turn coming down, a stopped one included — the Design contribution
    /// to what a window close or an app quit waits for. ``isBusy`` stops reporting a Turn the moment it
    /// is stopped, which is what the UI wants and the opposite of what a shutdown does.
    public var hasWorkInFlight: Bool { engine.hasTurnInFlight }

    /// Cancels an in-flight chat Turn, declining any question waiting on the user with it — the Design
    /// contribution to the Workflow-level stop-all. No-op when idle, and it reaches this Phase's engine
    /// and nothing else, so declining a Design question leaves the other Phases' agents running.
    public func cancel() {
        engine.cancel()
    }

    /// Fetches `origin` and raises the stale-worktree banner when the worktree has no commits of its own
    /// and trails `origin/<base>`. Runs only in Intake. Any git failure gives up silently, and the check
    /// never holds Send while in flight: a Turn started before it resolves discards its result.
    func checkBaseFreshness() async {
        guard engine.isIntake else { return }
        let client = worktreeClient
        let worktree = worktree
        let runBefore = engine.runTask
        let lag = try? await Task.detached { try client.baseLag(worktree) }.value
        guard let lag, !Task.isCancelled, engine.isIntake, engine.runTask == runBefore else { return }
        baseFreshness = .behind(lag)
    }

    /// Fast-forwards the worktree to `origin/<base>` from the banner's Update, retrying after a failure.
    /// Success hides the banner quietly and releases Send; a failure keeps Send held and shows git's error
    /// in the banner.
    func updateToBase() async {
        let lag: BaseLag
        switch baseFreshness {
        case .behind(let behind), .failed(let behind, _):
            lag = behind
        case .hidden, .updating:
            return
        }
        baseFreshness = .updating(lag)
        let client = worktreeClient
        let worktree = worktree
        do {
            try await Task.detached { try client.fastForwardToBase(worktree) }.value
            baseFreshness = .hidden
        } catch {
            baseFreshness = .failed(lag, message: error.localizedDescription)
        }
    }

    /// Hides the stale-worktree banner and releases Send. Not while an update is running: its outcome
    /// decides the banner.
    func dismissBaseFreshness() {
        if case .updating = baseFreshness { return }
        baseFreshness = .hidden
    }

    public var isGenerateSummaryAvailable: Bool {
        engine.session != nil
    }

    static let finalizationPrompt = """
        Produce the complete design summary now and save it by calling the write_artifact tool with the \
        full markdown document.
        """

    /// The finalization Turn's origin: the label the Chat shows in place of ``finalizationPrompt``.
    static let finalizationOrigin = TurnOrigin.host(label: "Generate Design Summary")

    /// Runs the finalization Turn and completes the Phase only on a verified `write_artifact` write.
    ///
    /// `write_artifact` is switched on for this Turn alone (ADR 0012), carrying the summary's path, so no
    /// grill Turn can write. The completion gate is transactional like Allocate's: snapshot the
    /// destination file first, run the Turn, and complete only if it now exists, is non-empty, and
    /// (re-running over an existing file) its modification time advanced. A Turn that never called the
    /// tool leaves the file untouched and surfaces an error instead of falsely completing.
    public func generateSummary() {
        guard engine.session != nil, !engine.isComposerLocked else { return }
        runTask = engine.run { [self] in
            let url = summaryURL()
            let before = artifactSnapshot(at: url)
            try await engine.send(
                Self.finalizationPrompt, origin: Self.finalizationOrigin, switchingOn: .writeArtifact(url)
            )
            guard artifactWasWritten(at: url, since: before) else {
                throw DesignError.summaryNotWritten
            }
            try database.completePhase(
                workflowID: workflowID, kind: .design, artifactPath: url.path,
                id: uuid(), now: now
            )
            nameSuggestion = suggestedName(summaryURL: url)
        }
    }

    /// Declines the pending ``nameSuggestion``, or forgets it once it has been used.
    public func dismissNameSuggestion() {
        nameSuggestion = nil
    }

    /// The name the summary Turn's closing message suggests, unless the Workflow already goes by it.
    private func suggestedName(summaryURL url: URL) -> WorkflowNameSuggestion? {
        let closingMessage = engine.session.flatMap {
            try? database.latestTurnFinalAnswer(sessionID: $0.id.rawValue)
        }
        guard let suggestion = WorkflowNameSuggestion(
            closingMessage: closingMessage,
            summary: try? String(contentsOf: url, encoding: .utf8)
        ) else { return nil }
        let workflowID = workflowID
        let row = try? database.read { db in
            try WorkflowRow.where { $0.id.eq(workflowID) }.fetchOne(db)
        }
        guard let row else { return suggestion }
        return suggestion.isCurrentName(of: row) ? nil : suggestion
    }

    private func summaryURL() -> URL {
        workflowDirectory
            .appending(path: "phases/design", directoryHint: .isDirectory)
            .appending(path: "summary.md")
    }
}

enum DesignError: LocalizedError {
    case summaryNotWritten

    var errorDescription: String? {
        switch self {
        case .summaryNotWritten:
            "The design summary was not saved — the agent must call write_artifact to write it."
        }
    }
}
