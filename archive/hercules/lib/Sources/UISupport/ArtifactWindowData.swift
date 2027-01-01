import Foundation

/// Identifies an Artifact viewer window: the markdown file it shows and which Artifact that is. Opening a
/// value with the same `url` and `kind` again brings its existing window to the front. `workflowName` only
/// titles the window, as of when it opened, and isn't part of its identity — so renaming the Workflow
/// doesn't open a second window on the same file.
public struct ArtifactWindowData: Codable, Hashable, Sendable {
    public enum Kind: String, Codable, Hashable, Sendable {
        case designSummary
        case prd

        public var title: String {
            switch self {
            case .designSummary: "Design Summary"
            case .prd: "PRD"
            }
        }
    }

    public let url: URL
    public let kind: Kind
    public let workflowName: String

    public init(url: URL, kind: Kind, workflowName: String) {
        self.url = url
        self.kind = kind
        self.workflowName = workflowName
    }

    /// `<Workflow name> — Design Summary` or `<Workflow name> — PRD`.
    public var windowTitle: String {
        "\(workflowName) — \(kind.title)"
    }

    public static func == (lhs: Self, rhs: Self) -> Bool {
        lhs.url == rhs.url && lhs.kind == rhs.kind
    }

    public func hash(into hasher: inout Hasher) {
        hasher.combine(url)
        hasher.combine(kind)
    }
}
