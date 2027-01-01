import Foundation
import SQLiteData

// Per-node activity counters surfaced on the Execute/Validate DAG cards, derived live from the
// `message_run`/`tool_call`/`turn` rows the Agent writes as the Turn streams, so an in-progress card
// ticks up without polling.

/// The raw activity tallies for one run, before the feature model turns them into a render-ready
/// `NodeActivity` (which resolves live-vs-frozen elapsed and hides cost while running).
public struct ActivityCounts: Equatable, Sendable {
    /// `tool_call` rows — the actions taken, each counted once however often it was updated.
    public var tools: Int
    /// `message_run` rows, message and thought alike — the agent's non-tool content.
    public var steps: Int
    /// Earliest Turn start of the run — the anchor a live elapsed timer counts from.
    public var startedAt: Date?
    /// Finalized wall-clock (summed across the run's Turns); `nil` until a Turn finishes.
    public var durationMs: Int?
    /// The run's cost in USD, the sum of its Turns' own costs; `nil` when it reported none in USD.
    public var costUSD: Double?

    public init(
        tools: Int = 0,
        steps: Int = 0,
        startedAt: Date? = nil,
        durationMs: Int? = nil,
        costUSD: Double? = nil
    ) {
        self.tools = tools
        self.steps = steps
        self.startedAt = startedAt
        self.durationMs = durationMs
        self.costUSD = costUSD
    }
}

extension TurnRow {
    /// The Session's cumulative cost as of this Turn, when the agent reported it in USD.
    var cumulativeCostUSD: Double? {
        costCurrency == "USD" ? costAmount : nil
    }
}

/// What each of one Session's `turns` cost in USD on its own, keyed by Turn id: its cumulative cost less
/// the one before it. ACP reports cost for the whole Session, but an agent may keep that total in its
/// process, so a Turn on a fresh process — after a reconnect — can count again from zero. A cumulative
/// cost lower than the one before is taken as such a restart, and is all the Turn's own. A restart the
/// fresh process has already climbed past can't be told apart, so it is undercounted. A Turn that
/// reported no cost in USD maps to nothing.
public func ownCostsUSD(of turns: [TurnRow]) -> [UUID: Double] {
    var costs: [UUID: Double] = [:]
    var previous: Double?
    for turn in turns.sorted(by: { $0.createdAt < $1.createdAt }) {
        guard let cumulative = turn.cumulativeCostUSD else { continue }
        if let previous, cumulative >= previous {
            costs[turn.id] = cumulative - previous
        } else {
            costs[turn.id] = cumulative
        }
        previous = cumulative
    }
    return costs
}

/// Per-Issue activity for the Execute DAG, keyed by Issue `number`. A retried Issue has several
/// `execute` Sessions; only the latest is counted, so the card describes the most-recent attempt rather
/// than a lifetime sum, whose elapsed would be the meaningless sum of both runs' wall-clocks.
public struct IssueActivityRequest: FetchKeyRequest {
    public var workflowID: UUID

    public init(workflowID: UUID = UUID()) {
        self.workflowID = workflowID
    }

    public func fetch(_ db: Database) throws -> [Int: ActivityCounts] {
        // `execute` Sessions carry the `issueNumber` tag (ADR 0005). Ascending by `createdAt` so the last
        // write into the map per Issue is its latest run's Session.
        let sessions = try SessionRow
            .where { $0.workflowID.eq(workflowID) }
            .where { $0.kind.eq(SessionKind.execute.rawValue) }
            .where { !$0.isDeleted }
            .order { $0.createdAt.asc() }
            .fetchAll(db)

        var latestSessionByIssue: [Int: UUID] = [:]
        for session in sessions {
            if let number = session.issueNumber { latestSessionByIssue[number] = session.id }
        }
        guard !latestSessionByIssue.isEmpty else { return [:] }

        let issueBySession = Dictionary(
            uniqueKeysWithValues: latestSessionByIssue.map { ($0.value, $0.key) }
        )
        let counts = try activityCounts(forSessions: Set(issueBySession.keys), in: db)

        var result: [Int: ActivityCounts] = [:]
        for (session, number) in issueBySession {
            if let count = counts[session] { result[number] = count }
        }
        return result
    }
}

/// Per-Persona activity for the Validate board, keyed by the review Persona's `kind`. Each `review` row
/// forward-links its latest run's Session, so re-running a Persona repoints the link and the counters
/// reset to the new run.
public struct ReviewActivityRequest: FetchKeyRequest {
    public var workflowID: UUID

    public init(workflowID: UUID = UUID()) {
        self.workflowID = workflowID
    }

    public func fetch(_ db: Database) throws -> [String: ActivityCounts] {
        let reviews = try ReviewRow
            .where { $0.workflowID.eq(workflowID) }
            .where { !$0.isDeleted }
            .fetchAll(db)

        var kindBySession: [UUID: String] = [:]
        for review in reviews {
            if let session = review.sessionID { kindBySession[session] = review.kind }
        }
        guard !kindBySession.isEmpty else { return [:] }

        let counts = try activityCounts(forSessions: Set(kindBySession.keys), in: db)

        var result: [String: ActivityCounts] = [:]
        for (session, kind) in kindBySession {
            if let count = counts[session] { result[kind] = count }
        }
        return result
    }
}

/// Live activity for the big-path PRD checkpoint, surfaced on Allocate's progress panel. The checkpoint
/// runs as one Turn in the workflow's `.design` Session (the to-prd Skill resumes the live grill), so
/// its activity is that **single Turn's** counts — *not* the whole Session's, which would fold in every
/// grill Turn and drag the elapsed anchor back to when the grill began. The Turn is the latest one
/// created after the Design→Allocate cutover boundary (the completed `design` Phase's `updatedAt`);
/// everything at or before that instant is the grill. Returns `nil` until such a Turn lands, so the
/// panel shows a bare spinner rather than a stale grill count.
public struct PRDCheckpointActivityRequest: FetchKeyRequest {
    public var workflowID: UUID

    public init(workflowID: UUID = UUID()) {
        self.workflowID = workflowID
    }

    public func fetch(_ db: Database) throws -> ActivityCounts? {
        guard let boundary = try completedPhaseRow(db, workflowID: workflowID, kind: .design)?.updatedAt
        else { return nil }

        let session = try SessionRow
            .where { $0.workflowID.eq(workflowID) }
            .where { $0.kind.eq(SessionKind.design.rawValue) }
            .where { !$0.isDeleted }
            .order { $0.createdAt.asc() }
            .fetchOne(db)
        guard let sessionID = session?.id else { return nil }

        // A regenerate supersedes an earlier checkpoint Turn. Picked in Swift, mirroring this file's
        // aggregate-in-Swift style, rather than via a date predicate.
        let turns = try TurnRow
            .where { !$0.isDeleted }
            .where { $0.sessionID.eq(sessionID) }
            .fetchAll(db)
        guard let turn = turns
            .filter({ $0.createdAt > boundary })
            .max(by: { $0.createdAt < $1.createdAt })
        else { return nil }

        return ActivityCounts(
            tools: try ToolCallRow.where { !$0.isDeleted && $0.turnID.eq(turn.id) }.fetchCount(db),
            steps: try MessageRunRow.where { !$0.isDeleted && $0.turnID.eq(turn.id) }.fetchCount(db),
            startedAt: turn.createdAt,
            durationMs: turn.durationMs,
            costUSD: ownCostsUSD(of: turns)[turn.id]
        )
    }
}

/// Tallies message runs and tool calls per Session, folding in each Turn's start, duration and own
/// cost. Aggregated in Swift (mirroring `IssueFailureReasonsRequest`) rather than via a grouped SQL
/// query. A Session with no Turns yet maps to nothing — its card shows no
/// footer until the first Turn row lands.
func activityCounts(forSessions sessionIDs: Set<UUID>, in db: Database) throws -> [UUID: ActivityCounts] {
    guard !sessionIDs.isEmpty else { return [:] }

    let turns = try TurnRow
        .where { !$0.isDeleted }
        .where { $0.sessionID.in(sessionIDs) }
        .fetchAll(db)
    guard !turns.isEmpty else { return [:] }

    let sessionByTurn = Dictionary(uniqueKeysWithValues: turns.map { ($0.id, $0.sessionID) })

    var costs: [UUID: Double] = [:]
    for sessionTurns in Dictionary(grouping: turns, by: \.sessionID).values {
        costs.merge(ownCostsUSD(of: sessionTurns)) { $1 }
    }

    var counts: [UUID: ActivityCounts] = [:]
    for turn in turns {
        var entry = counts[turn.sessionID] ?? ActivityCounts()
        entry.startedAt = [entry.startedAt, turn.createdAt].compactMap { $0 }.min()
        if let duration = turn.durationMs { entry.durationMs = (entry.durationMs ?? 0) + duration }
        if let cost = costs[turn.id] { entry.costUSD = (entry.costUSD ?? 0) + cost }
        counts[turn.sessionID] = entry
    }

    let turnIDs = Set(turns.map(\.id))
    let toolCalls = try ToolCallRow
        .where { !$0.isDeleted }
        .where { $0.turnID.in(turnIDs) }
        .fetchAll(db)
    for toolCall in toolCalls {
        guard let session = sessionByTurn[toolCall.turnID] else { continue }
        counts[session, default: ActivityCounts()].tools += 1
    }
    let messageRuns = try MessageRunRow
        .where { !$0.isDeleted }
        .where { $0.turnID.in(turnIDs) }
        .fetchAll(db)
    for messageRun in messageRuns {
        guard let session = sessionByTurn[messageRun.turnID] else { continue }
        counts[session, default: ActivityCounts()].steps += 1
    }

    return counts
}
