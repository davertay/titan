import ACP
import Dependencies
import Foundation
import os
import Store

/// Answers an agent's requests to the client. Hercules offers agents no file system or terminal
/// services, so the only request it answers is `session/request_permission`, and it answers every one
/// at once, by ``PermissionPolicy``, without asking anybody — so no Turn ever waits on a prompt nobody
/// sees. Each decision goes to the ``PermissionLog``, and its verdict to `recordVerdict`, which records it
/// on the call's `tool_call` row in the Session named by the request.
enum PermissionAnswer {
    static func answer(
        _ request: JSONRPCRequest,
        mode: AgentMode,
        sessionID: Session.ID,
        log: PermissionLog,
        recordVerdict: (SessionId, ToolCallId, ToolCallPermission) -> Void
    ) throws -> JSONValue {
        guard request.method == ACPMethod.Client.sessionRequestPermission else {
            throw JSONRPCError.methodNotFound(request.method)
        }
        let permission = try (request.params ?? .null).decode(as: RequestPermissionRequest.self)
        let verdict = PermissionPolicy.verdict(for: permission.toolCall, mode: mode)
        let kinds: [PermissionOptionKind] = switch verdict {
        case .allow: [.allowOnce, .allowAlways]
        case .refuse: [.rejectOnce, .rejectAlways]
        }
        let option = kinds.lazy.compactMap { kind in permission.options.first { $0.kind == kind } }.first
        let outcome: RequestPermissionOutcome = option.map { .selected(SelectedPermissionOutcome(optionId: $0.optionId)) }
            ?? .cancelled
        log.record(PermissionDecision(
            sessionID: sessionID,
            toolCallID: permission.toolCall.toolCallId,
            title: permission.toolCall.title,
            kind: permission.toolCall.kind,
            command: permission.toolCall.kind == .execute ? ToolCallCommand(toolCall: permission.toolCall) : nil,
            verdict: verdict,
            optionID: option?.optionId
        ))
        recordVerdict(permission.sessionId, permission.toolCall.toolCallId, verdict.toolCallPermission)
        return try JSONValue(encoding: RequestPermissionResponse(outcome: outcome))
    }
}

extension PermissionPolicy.Verdict {
    /// The verdict as the Store records it on the call's row.
    var toolCallPermission: ToolCallPermission {
        switch self {
        case .allow: .allowed
        case .refuse: .refused
        }
    }
}

/// One answer to a permission request: which Session asked, about which tool call, what kind of request
/// it was, and how Hercules answered.
struct PermissionDecision: Equatable, Sendable {
    var sessionID: Session.ID
    var toolCallID: ToolCallId
    var title: String?
    /// The kind of tool call the agent asked about; `nil` when it gave none.
    var kind: ToolKind?
    /// For an `execute` request, the command it wants to run, when the agent said.
    var command: ToolCallCommand?
    var verdict: PermissionPolicy.Verdict
    /// The option chosen for the verdict; `nil` when the agent offered none to match it, and the request
    /// was answered `cancelled` instead.
    var optionID: PermissionOptionId?
}

/// Where permission decisions are recorded: the unified log, under the `permissions` category.
struct PermissionLog: Sendable {
    var record: @Sendable (PermissionDecision) -> Void
}

extension PermissionLog: DependencyKey {
    static let liveValue = PermissionLog { decision in
        let logger = Logger(subsystem: "com.kerador.hercules", category: "permissions")
        let verdict = switch decision.verdict {
        case .allow: "allowed"
        case .refuse: "refused"
        }
        let answer = decision.optionID.map { "option \($0)" } ?? "cancelled, no matching option"
        let kind = decision.kind?.rawValue ?? "unspecified"
        let detail = decision.command?.description ?? decision.title ?? ""
        logger.info(
            "Session \(decision.sessionID.rawValue.uuidString, privacy: .public) \(verdict, privacy: .public) \(kind, privacy: .public) tool call \(decision.toolCallID, privacy: .public) (\(answer, privacy: .public)): \(detail, privacy: .public)"
        )
    }
    static let testValue = liveValue
}

extension DependencyValues {
    var permissionLog: PermissionLog {
        get { self[PermissionLog.self] }
        set { self[PermissionLog.self] = newValue }
    }
}
