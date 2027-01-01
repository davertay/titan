import Dependencies
import Foundation
import MCP
import SQLiteData
import Store

// The seam below the MCP transport, driven directly by tests without real stdio.

/// The `submit_review` tool's arguments: the model supplies only the Summary. The review it lands on is
/// the one the Session runs, fixed by the launch context, so a call can't write another Persona's Review.
public struct SubmitReviewArguments: Codable, Equatable, Sendable {
    public var summary: String

    public init(summary: String) {
        self.summary = summary
    }

    /// Throws when the required field is missing or the wrong type — reported back as a tool error.
    public init(mcpArguments: [String: Value]?) throws {
        let data = try JSONEncoder().encode(Value.object(mcpArguments ?? [:]))
        self = try JSONDecoder().decode(SubmitReviewArguments.self, from: data)
    }
}

public enum SubmitReviewError: Error, Equatable, CustomStringConvertible {
    /// A blank Summary would read as findings of nothing; the model is told to send its real one.
    case emptySummary
    /// The Session runs no review — it isn't a Persona's, or its review has already been settled.
    case noRunningReview

    public var description: String {
        switch self {
        case .emptySummary:
            "the summary is empty. Call it again with your full review Summary."
        case .noRunningReview:
            "no Review is running for this Session."
        }
    }
}

/// Validate's `submit_review` — writes the Persona's Summary onto the Review its Session runs (ADR 0006).
/// The Validate orchestrator reads it back when the Turn ends, and fails a Review that has none.
public func submitReview(
    _ arguments: SubmitReviewArguments,
    workflowID: UUID,
    sessionID: UUID,
    into database: any DatabaseWriter
) throws {
    @Dependency(\.date.now) var now

    guard !arguments.summary.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
        throw SubmitReviewError.emptySummary
    }
    guard try database.submitReviewSummary(
        workflowID: workflowID, sessionID: sessionID, summary: arguments.summary, now: now
    ) else {
        throw SubmitReviewError.noRunningReview
    }
}
