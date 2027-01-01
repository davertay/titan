import Chat
import Foundation
import Store

/// Which way Allocate carves Issues, chosen live once the user has seen how the grill went.
public enum AllocateFork: String, Sendable, CaseIterable, Identifiable {
    /// Carve straight from the live grill conversation — no PRD, no document round-trip.
    case small
    /// Propose from the PRD and Design summary in a fresh Session — the document-bridged path.
    case big

    public var id: Self { self }
}

/// The grill's small/big verdict, recovered from the sentinel it appends to its closing message. It rides
/// the message, never `write_artifact` (which stays generic), so dropping the sentinel parse entirely
/// leaves a working Allocate on its static default — the recommendation is a pure convenience layer.
public struct AllocateRecommendation: Equatable, Sendable {
    /// The pre-selected fork: `.big` when the grill recommends distilling a PRD first, `.small` when it
    /// recommends carving straight from the live grill.
    public let fork: AllocateFork
    /// The grill's plain-language verdict and reasoning, the sentinel line stripped — surfaced beside the
    /// two fork choices so the user decides with the rationale in view.
    public let rationale: String

    /// Recovers the grill's recommendation from a `.design` transcript. The grill appends a
    /// `prd_recommended` sentinel to its closing verdict; the carve/propose turns that follow never emit
    /// one, so the last reply run carrying a sentinel *is* that closing verdict. Returns `nil` when no
    /// reply carries the sentinel.
    static func parse(from turns: [TranscriptTurn]) -> AllocateRecommendation? {
        for entry in turns.flatMap(\.entries).reversed() {
            guard case .reply(let run) = entry,
                  let prdRecommended = parsePRDRecommended(from: run.text)
            else { continue }
            return AllocateRecommendation(
                fork: prdRecommended ? .big : .small,
                rationale: rationale(strippingSentinelFrom: run.text)
            )
        }
        return nil
    }

    /// The `prd_recommended` boolean carried by the text, or `nil` when it carries no sentinel. The sentinel
    /// is a trivial single-boolean carrier the grill appends to its closing message, e.g.
    /// `<!-- prd_recommended: true -->`, read leniently through ``sentinelValue(_:in:)``; `true` → the
    /// PRD/big path, `false` → the small path.
    static func parsePRDRecommended(from text: String) -> Bool? {
        switch sentinelValue("prd_recommended", in: text)?.lowercased() {
        case "true": true
        case "false": false
        default: nil
        }
    }

    /// The closing message's prose with its sentinel lines removed, for display beside the fork choices.
    private static func rationale(strippingSentinelFrom text: String) -> String {
        text
            .components(separatedBy: "\n")
            .filter { parsePRDRecommended(from: $0) == nil && !isSentinelLine($0) }
            .joined(separator: "\n")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
