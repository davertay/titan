import ACP
import Dependencies
import Foundation
import IssueReporting
import SQLiteData
import Store
import Synchronization

/// Projects one Turn's `session/update` notifications into its Transcript rows as they arrive, so the
/// Chat and the Execute and Validate cards render the Turn live (ADR 0002, ADR 0003):
/// - consecutive agent message chunks are one `message_run` row, and so are consecutive thought chunks;
///   a run ends when another row starts;
/// - each tool call is one `tool_call` row, updated in place by its id;
/// - the latest plan is the Turn's one `plan` row;
/// - the latest usage is recorded on the `turn` row.
///
/// It also records how Hercules answered each permission request on the call's `tool_call` row, which
/// isn't a `session/update`, so no `session_update` row goes with it.
///
/// Each projected update's original JSON is stored in a `session_update` row pointing at the row it was
/// projected into. Every other update is ignored. A write that fails is reported rather than thrown, so
/// a Store hiccup can't fail a Turn the agent is still running.
final class TranscriptProjection: Sendable {
    private let database: any DatabaseWriter
    private let turnID: UUID
    private let uuid: UUIDGenerator
    private let date: DateGenerator
    private let state = Mutex(State())

    private struct MessageRun {
        var id: UUID
        var kind: MessageRunKind
        var text: String
    }

    private struct State {
        /// The next `position` for a `message_run` or `tool_call` row.
        var nextPosition = 0
        var nextSequence = 0
        /// The run the next chunk of its kind extends: the Turn's last row, when that is a message run.
        var openRun: MessageRun?
        var lastMessageText: String?
        var toolCalls: [ToolCallId: ToolCallRow] = [:]
        /// Verdicts on calls the Turn hasn't heard of yet, applied when the call's row starts.
        var pendingPermissions: [ToolCallId: ToolCallPermission] = [:]
        var planID: UUID?
    }

    init(database: any DatabaseWriter, turnID: UUID) {
        @Dependency(\.uuid) var uuid
        @Dependency(\.date) var date
        self.database = database
        self.turnID = turnID
        self.uuid = uuid
        self.date = date
    }

    /// Projects `update`, whose original JSON is `json`.
    func project(_ update: SessionUpdate, json: JSONValue) {
        state.withLock { state in
            let now = date.now
            let write: (Database) throws -> UUID
            switch update {
            case .agentMessageChunk(let chunk):
                write = appendChunk(chunk, to: .message, in: &state, at: now)
            case .agentThoughtChunk(let chunk):
                write = appendChunk(chunk, to: .thought, in: &state, at: now)
            case .toolCall(let call):
                write = upsertToolCall(call.toolCallId, in: &state, at: now) { row in
                    row.title = call.title
                    row.kind = call.kind?.rawValue
                    row.status = (call.status ?? .pending).rawValue
                    row.content = Self.jsonText(call.content ?? [])
                    row.locations = Self.jsonText(call.locations ?? [])
                    row.rawInput = call.rawInput.map(Self.jsonText)
                    row.rawOutput = call.rawOutput.map(Self.jsonText)
                }
            case .toolCallUpdate(let update):
                write = upsertToolCall(update.toolCallId, in: &state, at: now) { row in
                    if let title = update.title { row.title = title }
                    if let kind = update.kind { row.kind = kind.rawValue }
                    if let status = update.status { row.status = status.rawValue }
                    if let content = update.content { row.content = Self.jsonText(content) }
                    if let locations = update.locations { row.locations = Self.jsonText(locations) }
                    if let rawInput = update.rawInput { row.rawInput = Self.jsonText(rawInput) }
                    if let rawOutput = update.rawOutput { row.rawOutput = Self.jsonText(rawOutput) }
                }
            case .plan(let plan):
                write = replacePlan(plan, in: &state, at: now)
            case .usageUpdate(let usage):
                write = { [turnID] db in
                    try TurnRow
                        .find(turnID)
                        .update {
                            $0.contextTokens = #bind(usage.used)
                            $0.contextWindow = #bind(usage.size)
                            $0.costAmount = #bind(usage.cost?.amount)
                            $0.costCurrency = #bind(usage.cost?.currency)
                            $0.updatedAt = now
                        }
                        .execute(db)
                    return turnID
                }
            default:
                return
            }

            let rawID = uuid()
            let sequence = state.nextSequence
            state.nextSequence += 1
            let json = Self.jsonText(json)
            withErrorReporting {
                try database.write { [turnID] db in
                    let targetID = try write(db)
                    try SessionUpdateRow.insert {
                        SessionUpdateRow(
                            id: rawID, turnID: turnID, sequence: sequence, targetID: targetID, json: json,
                            createdAt: now, updatedAt: now
                        )
                    }
                    .execute(db)
                }
            }
        }
    }

    /// Records how Hercules answered the agent's permission request for the call `id` on the call's row.
    /// The request may come before the `tool_call` update that starts the row, so a verdict on a call the
    /// Turn hasn't heard of is held until the row starts.
    func recordPermission(_ permission: ToolCallPermission, for id: ToolCallId) {
        state.withLock { state in
            guard var row = state.toolCalls[id] else {
                state.pendingPermissions[id] = permission
                return
            }
            let now = date.now
            row.permission = permission.rawValue
            row.updatedAt = now
            state.toolCalls[id] = row
            withErrorReporting {
                try database.write { [row] db in
                    try ToolCallRow
                        .find(row.id)
                        .update {
                            $0.permission = #bind(row.permission)
                            $0.updatedAt = now
                        }
                        .execute(db)
                }
            }
        }
    }

    /// Finalizes the Turn's row: its outcome, its duration, and the text of its last message run as the
    /// agent's final answer.
    func finish(isError: Bool, durationMs: Int?) {
        let finalAnswer = state.withLock { $0.lastMessageText }
        let now = date.now
        withErrorReporting {
            try database.write { db in
                try TurnRow
                    .find(turnID)
                    .update {
                        $0.finalAnswer = #bind(finalAnswer)
                        $0.isError = isError
                        $0.durationMs = durationMs
                        $0.updatedAt = now
                    }
                    .execute(db)
            }
        }
    }

    private func appendChunk(
        _ chunk: ContentChunk, to kind: MessageRunKind, in state: inout State, at now: Date
    ) -> (Database) throws -> UUID {
        let text = if case .text(let content) = chunk.content { content.text } else { "" }
        if var run = state.openRun, run.kind == kind {
            run.text += text
            state.openRun = run
            if kind == .message { state.lastMessageText = run.text }
            return { db in
                try MessageRunRow
                    .find(run.id)
                    .update {
                        $0.text = run.text
                        $0.updatedAt = now
                    }
                    .execute(db)
                return run.id
            }
        }
        let row = MessageRunRow(
            id: uuid(), turnID: turnID, position: takePosition(&state), kind: kind.rawValue, text: text,
            createdAt: now, updatedAt: now
        )
        state.openRun = MessageRun(id: row.id, kind: kind, text: text)
        if kind == .message { state.lastMessageText = text }
        return { db in
            try MessageRunRow.insert { row }.execute(db)
            return row.id
        }
    }

    /// Applies `change` to the tool call's row, starting the row — with any verdict already given on the
    /// call — if this is the first the Turn has heard of the call.
    private func upsertToolCall(
        _ id: ToolCallId, in state: inout State, at now: Date, _ change: (inout ToolCallRow) -> Void
    ) -> (Database) throws -> UUID {
        let existing = state.toolCalls[id]
        var row = existing ?? ToolCallRow(
            id: uuid(), turnID: turnID, position: takePosition(&state), toolCallID: id,
            permission: state.pendingPermissions.removeValue(forKey: id)?.rawValue,
            createdAt: now, updatedAt: now
        )
        change(&row)
        row.updatedAt = now
        state.toolCalls[id] = row
        return { [row] db in
            if existing == nil {
                try ToolCallRow.insert { row }.execute(db)
            } else {
                try ToolCallRow.update(row).execute(db)
            }
            return row.id
        }
    }

    private func replacePlan(_ plan: Plan, in state: inout State, at now: Date) -> (Database) throws -> UUID {
        let entries = Self.jsonText(plan.entries)
        if let id = state.planID {
            return { db in
                try PlanRow
                    .find(id)
                    .update {
                        $0.entries = entries
                        $0.updatedAt = now
                    }
                    .execute(db)
                return id
            }
        }
        let row = PlanRow(id: uuid(), turnID: turnID, entries: entries, createdAt: now, updatedAt: now)
        state.planID = row.id
        return { db in
            try PlanRow.insert { row }.execute(db)
            return row.id
        }
    }

    /// The next place in the Turn, which closes any open message run.
    private func takePosition(_ state: inout State) -> Int {
        state.openRun = nil
        defer { state.nextPosition += 1 }
        return state.nextPosition
    }

    private static func jsonText(_ value: some Encodable) -> String {
        guard let data = try? JSONValue(encoding: value).serialized() else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }
}
