import Agent
import Dependencies
import Foundation
import Observation
import Skills
import SQLiteData
import Store

/// Drives a user/assistant chat over a single Session. The first `send` starts it; follow-ups resume.
/// Nothing is held in memory for display — the chat renders purely by observing the Workflow database,
/// so the assistant's text streams in live as the Agent projects it (ADR 0003). Hosts (e.g. `Design`)
/// embed the engine and layer their own behavior on top.
///
/// An attended engine — one of an attended kind, or one bound to a Session with `attended: true` —
/// switches `ask_user` on for every Turn it sends, so the surface driving it must render its
/// ``pendingQuestion`` — ``ChatTranscript`` does, and a host that shows something else while the Turn
/// runs (Allocate's PRD progress panel) embeds a ``ChatQuestionSlot``. A question with no card on screen
/// blocks its Turn with nobody able to answer it.
@MainActor
@Observable
public final class ChatEngine {
    @ObservationIgnored
    @Dependency(\.agentClient) private var agentClient

    /// Times the grace a declined question is given before its Turn is stopped. Injectable so a test can
    /// hold every engine stopped at once against one deadline it advances itself.
    @ObservationIgnored
    @Dependency(\.continuousClock) private var clock

    /// Internal rather than private so ``TranscriptViewerButton/init(title:engine:)`` can open the
    /// engine's Session on the store it is projected into.
    @ObservationIgnored
    let database: any DatabaseWriter

    @ObservationIgnored
    private let worktree: URL

    @ObservationIgnored
    private let mode: AgentMode

    @ObservationIgnored
    private let workflowID: UUID

    /// Scopes the conversation observation and Session rediscovery to this Workflow's Session of this
    /// kind (ADR 0005).
    @ObservationIgnored
    private let kind: SessionKind

    /// Whether this engine's Turns are attended: switch `ask_user` on and put the agent's questions to
    /// ``pendingQuestion``. The kind's own answer unless the engine was bound to a Session with an
    /// override.
    @ObservationIgnored
    private let isAttended: Bool

    /// The Skill every Turn of this engine runs under (ADR 0013). Given per Turn, since engines sharing
    /// one Session can each bring their own.
    @ObservationIgnored
    private let skill: SkillResource?

    @ObservationIgnored
    private let addDirs: [URL]

    /// Updates as the Harness streams `session/update` notifications, which is what makes the assistant's
    /// reply appear before the Turn ends. The scope is stable for the engine's lifetime, so a new
    /// Session's Turns are picked up once its row exists.
    @ObservationIgnored
    @Fetch var conversation = ConversationRequest.Value()

    /// The existing Session row for this `(workflowID, kind)`, *observed* so a Session created after this
    /// engine was constructed is picked up reactively (ADR 0005). Seeded synchronously at construction so
    /// ``session`` is available immediately — Allocate's design-resuming engines are built before their
    /// Session exists.
    @ObservationIgnored
    @Fetch var existingSessionRow: SessionRow?

    /// Pinned once *this* engine's own Turn starts or resumes a Session — or from construction, for an
    /// engine bound to one — taking precedence over the live ``existingSessionRow`` lookup so follow-ups
    /// resume the exact Session this engine drove.
    private var startedSession: Session?

    /// The Session this engine drives, or `nil` if none exists yet: the Turn-pinned Session once this
    /// engine has started one, else resolved live from ``existingSessionRow`` — so a follow-up resumes a
    /// Session a sibling engine created, rather than spuriously starting a second.
    public var session: Session? {
        if let startedSession { return startedSession }
        guard let row = existingSessionRow,
              let mode = AgentMode(rawValue: row.mode),
              let kind = SessionKind(rawValue: row.kind)
        else { return nil }
        return Session(
            id: Session.ID(rawValue: row.id),
            worktree: URL(fileURLWithPath: row.worktreePath),
            mode: mode,
            kind: kind,
            addDirs: addDirs
        )
    }

    @ObservationIgnored
    public var runTask: Task<Void, Never>?

    /// The stop in flight: the grace a declined question is given to reach the agent and come back,
    /// after which the Turn is cancelled. `nil` unless a stop is unwinding, and retained so a test can
    /// await the stop rather than the wall clock.
    @ObservationIgnored
    private(set) var stopTask: Task<Void, Never>?

    /// Set the moment a stop begins and cleared when the next Turn starts. While it holds, a question
    /// arriving from the Turn being stopped is declined without ever reaching the screen — the model
    /// retries a failed call, and a question the user has just declined coming back as a second card is
    /// exactly what Cancel promises not to do.
    private var isStopping = false

    public var draftText = ""
    public var isRunning = false

    /// Whether a Turn is still under way — from the moment it starts until it has finished unwinding,
    /// the Harness's own teardown included.
    ///
    /// A different question from ``isRunning``, which a stop clears eagerly so the stop shows on screen
    /// at once while the Turn behind it is still coming down. Closing the window and quitting the app
    /// wait on *this* one, because what they are waiting for is the Harness to actually be gone rather
    /// than for the UI to say so.
    public private(set) var hasTurnInFlight = false

    /// Set only for failures that never reach the database (e.g. the Harness binary is missing).
    public var errorText: String?

    /// Whether the last stop declined a question on its way down — the card's Cancel, or a stop that
    /// caught a question waiting. Cleared when the next Turn starts, so a host can tell a Turn the user
    /// declined from one that failed on its own.
    public private(set) var declinedAQuestion = false

    /// The Sessions some Turn is holding, from any engine (``AgentClient/busySessions``).
    private var busySessionIDs: Set<Session.ID> = []

    @ObservationIgnored
    nonisolated(unsafe) private var busyObservation: Task<Void, Never>?

    /// Whether this engine's Session has a Turn under way — this engine's own or a sibling's on the same
    /// Session, such as Allocate's PRD Turn on the Design Session. A send now would be refused as busy, so
    /// the composer and the buttons that start Turns lock while it holds.
    public var isSessionBusy: Bool {
        guard let session else { return false }
        return busySessionIDs.contains(session.id)
    }

    /// Whether the composer's text field is locked: a Turn of this engine, or of any engine on the Session.
    public var isComposerLocked: Bool { isRunning || isSessionBusy }

    /// Set by a host to hold Send — the button and Return — while something on screen wants the user's
    /// attention first, such as Design's stale-worktree banner. Unlike ``isComposerLocked`` it leaves the
    /// text field editable, so the user can keep drafting.
    public var sendHold = false

    /// The `ask_user` calls of the running Turn that are waiting on the user, oldest first.
    ///
    /// Never persisted, and never a Transcript row: a pending question is a blocked process holding an
    /// open request, so it cannot outlive the Turn that owns it, still less a restart.
    private(set) var pendingQuestions: [PendingQuestion] = []

    /// The call the card is showing. One at a time, with any second call queued behind rather than
    /// replacing it: the Harness abandons a call without telling anyone and the model retries, so two
    /// calls waiting at once is a thing that happens, and the one already on screen is the one the user
    /// is mid-answer on.
    var pendingQuestion: PendingQuestion? { pendingQuestions.first }

    /// Whether the running Turn is blocked on a question waiting for the user.
    public var isAwaitingAnswer: Bool { pendingQuestion != nil }

    /// Called once a ``run(_:)`` orchestration has ended, however it ended — finished, thrown or stopped —
    /// so a host can settle state the Turn may have changed (the Open Session sheet re-checks its Issue's
    /// commit). Runs before ``hasTurnInFlight`` clears, so nothing waiting on the Turn sees it gone first.
    public var onTurnEnd: (@MainActor () -> Void)?

    public init(
        worktree: URL,
        mode: AgentMode,
        workflowID: UUID,
        kind: SessionKind,
        skill: SkillResource? = nil,
        addDirs: [URL] = [],
        database: any DatabaseWriter
    ) {
        self.worktree = worktree
        self.mode = mode
        self.workflowID = workflowID
        self.kind = kind
        self.isAttended = kind.isAttended
        self.skill = skill
        self.addDirs = addDirs
        self.database = database
        _conversation = Fetch(
            wrappedValue: ConversationRequest.Value(),
            ConversationRequest(workflowID: workflowID, kind: kind),
            animation: .default
        )
        // The Skill and added directories are supplied by the consumer rather than stored (ADR 0013).
        _existingSessionRow = Fetch(
            wrappedValue: try? database.existingSession(workflowID: workflowID, kind: kind),
            ExistingSessionRequest(workflowID: workflowID, kind: kind),
            animation: .default
        )
        observeBusySessions()
    }

    /// An engine bound to one existing Session rather than to a `(workflowID, kind)` — for a kind with a
    /// Session per Issue or Persona, where the kind alone can't say which. It shows only that Session's
    /// conversation and resumes exactly that Session on every Turn, so it never starts one; `session`
    /// carries the directories its Turns' reconnected process is given.
    ///
    /// `attended` overrides the kind's default, so an `.execute` or `.validate` Session — unattended for
    /// its behind-the-scenes runs — can be driven from a surface with a card on screen. No switched
    /// writer is on for its Turns; `ask_user`, when attended, is the only switch.
    public init(
        session: Session,
        workflowID: UUID,
        skill: SkillResource? = nil,
        attended: Bool? = nil,
        database: any DatabaseWriter
    ) {
        self.worktree = session.worktree
        self.mode = session.mode
        self.workflowID = workflowID
        self.kind = session.kind
        self.isAttended = attended ?? session.kind.isAttended
        self.skill = skill
        self.addDirs = session.addDirs
        self.database = database
        startedSession = session
        _conversation = Fetch(
            wrappedValue: ConversationRequest.Value(),
            ConversationRequest(sessionID: session.id.rawValue),
            animation: .default
        )
        // Never consulted: the Session is pinned from construction, so there is nothing to rediscover.
        _existingSessionRow = Fetch(wrappedValue: nil)
        observeBusySessions()
    }

    private func observeBusySessions() {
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

    /// The conversation's Turns, each with its message runs and tool calls in order. Built from the shared
    /// `transcriptTurns` so the live chat and the read-only transcript view stay in sync.
    public var turns: [TranscriptTurn] {
        conversation.transcript()
    }

    /// The Turns created strictly after `boundary`. Lets the Allocate small path hide the grill turns
    /// that physically precede the carve in the shared `.design` conversation, so the surface reads as a
    /// clean new Phase. A `nil` boundary applies no filter and returns everything.
    public func turns(after boundary: Date?) -> [TranscriptTurn] {
        guard let boundary else { return turns }
        return turns.filter { $0.row.createdAt > boundary }
    }

    /// Empty-state condition: a host shows an intake prompt instead of an empty transcript.
    public var isIntake: Bool {
        conversation.turns.isEmpty && !isRunning && errorText == nil
    }

    public var isSendDisabled: Bool {
        draftText.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isComposerLocked || sendHold
    }

    public func submit() {
        let prompt = draftText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prompt.isEmpty, !isComposerLocked, !sendHold else { return }
        draftText = ""
        run { [self] in
            try await send(prompt, origin: .user)
        }
    }

    /// Runs one orchestration under the engine's run lifecycle — the wrapper every button-triggered Turn
    /// shares.
    ///
    /// The task is held as ``runTask`` however the Turn was started, so ``cancel()`` reaches it. A Turn a
    /// host started — a summary, a carve — is as much of the Workflow's running work as one the user
    /// typed, is as able to block on a question, and a window closing or the app quitting has to bring it
    /// down too. It is returned as well, for hosts that keep their own handle on it.
    @discardableResult
    public func run(_ operation: @escaping @MainActor () async throws -> Void) -> Task<Void, Never> {
        errorText = nil
        isRunning = true
        hasTurnInFlight = true
        // A fresh Turn is not the stopped one, so its questions are the user's to answer again.
        isStopping = false
        declinedAQuestion = false
        let task = Task {
            do {
                try await operation()
            } catch {
                errorText = error.localizedDescription
            }
            isRunning = false
            onTurnEnd?()
            // Last of all: this is the flag a shutdown waits on, and by here there is nothing left of the
            // Turn to wait for.
            hasTurnInFlight = false
        }
        runTask = task
        return task
    }

    /// How long a declined question is given to reach the agent and come back before the Turn is stopped
    /// from under it.
    ///
    /// The dismissal has to travel down to the blocked call and be returned to the Harness as the tool
    /// call's error-flagged result — a round trip of a poll interval and a little I/O, not of a human,
    /// which is why this is a couple of seconds and not a couple of minutes. Overshooting costs nothing
    /// anyone can see: the stop is already on screen and the Turn is one nobody is waiting on.
    /// Undershooting costs only the better message — `session/cancel` reaches the Harness with the call
    /// still open, and the Harness abandons it with a result of its own rather than the dismissal, which
    /// is well-formed, just less use to the agent on the next Turn.
    static let declinedQuestionGrace: Duration = .seconds(2)

    /// Stops an in-flight Turn, declining any question of it still waiting on the user first. A no-op
    /// when idle, and the engine is ready for a fresh Turn afterwards. Routed up through the chat-host
    /// models to the Workflow-level stop-all, so the toolbar's Stop and the card's own Cancel are one
    /// path with one outcome for the agent — they differ only in how much else goes down with them.
    public func cancel() {
        stop(afterDecliningAQuestion: false)
    }

    /// The whole stop sequence, shared by the toolbar's Stop and the card's Cancel.
    ///
    /// `afterDecliningAQuestion` is set by the card, which has already answered its own call on the way
    /// in; every *other* question of the Turn is declined here. Either way the order is the same and the
    /// order is the point: the waiting calls are answered, and only after the grace that lets those
    /// answers come back does `session/cancel` go, so every tool call the Harness started ends with its
    /// own result rather than being torn down mid-flight.
    ///
    /// ``isRunning`` is cleared ahead of all of it, so the UI reflects the stop at once rather than when
    /// the cancelled Turn has finished unwinding. The Turn itself takes the ordinary cancellation path
    /// and reads as a stopped Turn afterwards, which is the truth of it.
    ///
    /// Nothing here waits on anything, so several engines stopped in one pass — a Workflow-wide Stop with
    /// two Sessions blocked on questions at once — decline together and share the one grace between them
    /// rather than queueing one behind the other.
    private func stop(afterDecliningAQuestion declined: Bool) {
        guard !isStopping else { return }
        isStopping = true
        isRunning = false
        // Evaluated first and on its own: whatever else this Turn had waiting has just been answered too,
        // and it needs the same grace the card's own call does.
        let dismissedAny = dismissPendingQuestions()
        let hadQuestion = declined || dismissedAny
        declinedAQuestion = hadQuestion
        // Captured, so a Turn the user starts during the grace is not the one the stop lands on.
        let stopping = runTask
        guard hadQuestion else {
            stopping?.cancel()
            return
        }
        stopTask = Task { [clock] in
            try? await clock.sleep(for: Self.declinedQuestionGrace)
            stopping?.cancel()
        }
    }

    /// Renders `questions` as the live card and suspends the call that asked them until the user submits
    /// an answer — the Chat's half of the round trip, and the reason ``QuestionHandler`` is a callback:
    /// one invocation, one answer, no correlation to arrange.
    ///
    /// A call arriving after a stop has begun is declined where it stands and never reaches the screen.
    private func ask(_ questions: [Question]) async -> Answer {
        guard !isStopping else { return .cancelled }
        return await withCheckedContinuation { continuation in
            let id = UUID()
            pendingQuestions.append(
                PendingQuestion(
                    id: id,
                    questions: questions,
                    onCancel: { [weak self] in self?.stop(afterDecliningAQuestion: true) }
                ) { [weak self] answer in
                    self?.pendingQuestions.removeAll { $0.id == id }
                    continuation.resume(returning: answer)
                }
            )
        }
    }

    /// Ends every question still waiting when a Turn does, dismissing its card, and reports whether there
    /// was one.
    ///
    /// A question outlives its Turn only when the Turn ended without the call coming back for its answer
    /// — a stop, a torn-down Harness — and a card left on screen afterwards would be a live control with
    /// nobody on the other end of it. The call, if it is still there to hear it, is told what a dismissal
    /// tells it; an answer nobody is waiting on is inert.
    @discardableResult
    private func dismissPendingQuestions() -> Bool {
        let outstanding = pendingQuestions
        pendingQuestions = []
        for question in outstanding { question.resolve(.cancelled) }
        return !outstanding.isEmpty
    }

    /// Starts the Session on the first call and resumes it thereafter, returning once the Turn ends.
    /// `inputs` carries reference documents: their root is exposed to the agent and linked from the
    /// prompt.
    /// `tool` is switched on for this Turn only (ADR 0012) — a finalization's `write_artifact`, a
    /// commit's `create_issue` — and every other Turn switches none on.
    /// `origin` says who authored `prompt`: the composer's Turns are `user`, and a prompt a host sends
    /// from a button is `host` under that button's label, which the Chat shows in place of the prompt.
    public func send(
        _ prompt: String,
        origin: TurnOrigin,
        inputs: InputBundle? = nil,
        switchingOn tool: TurnTool? = nil
    ) async throws {
        // Whether a human is watching this Turn — whether it is *attended* — is asked per Turn, and
        // answered from the kind of Session it belongs to unless the engine was bound to its Session with
        // an override: the Chat-backed kinds are the ones with a card to render a question on, and an
        // Open Session sheet puts one over an Execute or Validate Session. Offering to answer is what
        // switches the question tool on for the Turn (ADR 0012), so an unattended engine offers nothing
        // and its agent's calls are refused rather than left blocking. Behind-the-scenes runs never reach
        // here at all — they go through the Agent directly.
        let onQuestion: QuestionHandler? = isAttended
            ? { @Sendable [weak self] questions in await self?.ask(questions) ?? .cancelled }
            : nil
        // Whatever the Turn's outcome, no question of it may stay on screen past it.
        defer { dismissPendingQuestions() }
        if let existing = session {
            startedSession = try await agentClient.send(
                SendRequest(
                    prompt: prompt,
                    origin: origin,
                    session: existing,
                    inputs: inputs,
                    database: database,
                    skill: skill,
                    switchedOnTool: tool,
                    onQuestion: onQuestion
                )
            )
        } else {
            startedSession = try await agentClient.start(
                StartRequest(
                    prompt: prompt,
                    origin: origin,
                    worktree: worktree,
                    mode: mode,
                    inputs: inputs,
                    database: database,
                    workflowID: workflowID,
                    kind: kind,
                    skill: skill,
                    addDirs: addDirs,
                    switchedOnTool: tool,
                    onQuestion: onQuestion
                )
            )
        }
    }
}

/// Reads one surface's Turns, message runs and tool calls in one transaction so they stay consistent
/// mid-Turn. The scope resolves to a set of Session IDs first, then reads those Sessions' rows:
/// - `.kind` — every Session of `kind` in `workflowID`, driving the live chat (ADR 0005).
/// - `.session` — a single Session, driving the read-only transcript view and a Session-bound engine so
///   a sibling Session of the same kind (e.g. another Issue's `execute` run) can't bleed its
///   conversation in.
struct ConversationRequest: FetchKeyRequest {
    enum Scope: Hashable, Sendable {
        case kind(workflowID: UUID, kind: SessionKind)
        case session(UUID)
    }

    var scope: Scope

    init(workflowID: UUID, kind: SessionKind) {
        scope = .kind(workflowID: workflowID, kind: kind)
    }

    init(sessionID: UUID) {
        scope = .session(sessionID)
    }

    struct Value: Equatable, Sendable {
        var turns: [TurnRow] = []
        var messageRuns: [MessageRunRow] = []
        var toolCalls: [ToolCallRow] = []

        func transcript() -> [TranscriptTurn] {
            transcriptTurns(turns: turns, messageRuns: messageRuns, toolCalls: toolCalls)
        }
    }

    func fetch(_ db: Database) throws -> Value {
        let sessionIDs: Set<UUID>
        switch scope {
        case let .kind(workflowID, kind):
            sessionIDs = Set(
                try SessionRow
                    .where { $0.workflowID.eq(workflowID) }
                    .where { $0.kind.eq(kind.rawValue) }
                    .fetchAll(db)
                    .map(\.id)
            )
        case let .session(sessionID):
            sessionIDs = [sessionID]
        }
        let turns = try TurnRow.fetchAll(db).filter { sessionIDs.contains($0.sessionID) }
        let turnIDs = Set(turns.map(\.id))
        return Value(
            turns: turns,
            messageRuns: try MessageRunRow.where { $0.turnID.in(turnIDs) }.fetchAll(db),
            toolCalls: try ToolCallRow.where { $0.turnID.in(turnIDs) }.fetchAll(db)
        )
    }
}
