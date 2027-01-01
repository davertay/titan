import Foundation

/// The longest slug ``slugify(_:)`` returns.
public let slugMaxLength = 50

/// Turns a title, or a slug the user typed, into a Workflow slug: diacritics folded to ASCII and
/// lowercased, each run of characters outside `[a-z0-9]` collapsed to one `-`, `-` trimmed from both ends,
/// and capped at ``slugMaxLength`` by cutting at the last `-` before the limit. The result is always a
/// valid git ref segment, or empty.
public func slugify(_ text: String) -> String {
    let folded = text
        .folding(options: .diacriticInsensitive, locale: Locale(identifier: "en_US_POSIX"))
        .lowercased()

    var slug = ""
    for character in folded.unicodeScalars {
        if ("a"..."z").contains(character) || ("0"..."9").contains(character) {
            slug.unicodeScalars.append(character)
        } else if !slug.isEmpty, slug.last != "-" {
            slug.append("-")
        }
    }
    slug = trimmingHyphens(slug)

    guard slug.count > slugMaxLength else { return slug }
    // One past the limit, so a `-` sitting exactly at the limit still counts as a clean cut.
    let window = slug.prefix(slugMaxLength + 1)
    let cut = window.lastIndex(of: "-").map { window[..<$0] } ?? slug.prefix(slugMaxLength)
    return trimmingHyphens(String(cut))
}

private func trimmingHyphens(_ text: String) -> String {
    text.trimmingCharacters(in: CharacterSet(charactersIn: "-"))
}

/// The prefix of the branches Hercules names for a Workflow when the config sets none.
public let defaultBranchPrefix = "hercules"

/// Turns a branch prefix as the user typed it into one git accepts: each `/`-separated part run through
/// ``slugify(_:)``, and empty parts dropped. Blank, `nil`, or nothing left falls back to
/// ``defaultBranchPrefix``.
public func normalizedBranchPrefix(_ raw: String?) -> String {
    let parts = (raw ?? "").split(separator: "/").map { slugify(String($0)) }.filter { !$0.isEmpty }
    return parts.isEmpty ? defaultBranchPrefix : parts.joined(separator: "/")
}

/// The Hercules branch for `segment` under `prefix`: `<prefix>/<segment>`.
public func herculesBranch(_ segment: String, prefix: String) -> String {
    "\(prefix)/\(segment)"
}

/// The first eight hex digits of a Workflow's id, lowercased: the part after the prefix of the branch its
/// worktree is created on, before the first push renames it to `<prefix>/<slug>`.
public func shortID(for id: UUID) -> String {
    String(id.uuidString.prefix(8)).lowercased()
}

/// The branch a Workflow's worktree is created on, `<prefix>/<shortID>`, before the first push renames it.
/// Creation, the rename at the first push, and deletion all name it through this.
public func originalBranch(for id: UUID, prefix: String) -> String {
    herculesBranch(shortID(for: id), prefix: prefix)
}

extension WorkflowRow {
    /// Whether the Workflow's branch has been pushed, which a stored pushed commit or pull request records.
    /// From then on the slug is locked and the branch is never renamed.
    public var isBranchPushed: Bool {
        pushedCommit != nil || pullRequestNumber != nil || pullRequestURL != nil
    }

    /// The branch the Workflow's worktree was created on: `<branchPrefix>/<shortID>`.
    public var createdBranch: String {
        herculesBranch(shortID(for: id), prefix: branchPrefix)
    }

    /// The name the worktree's branch takes at the first push: `<branchPrefix>/<slug>`, or, without a slug,
    /// `<branchPrefix>/<slugify(title)>`. `nil` when both are empty, so the branch keeps its
    /// ``createdBranch``.
    public var sluggedBranch: String? {
        let slug = slug.isEmpty ? slugify(title) : slug
        return slug.isEmpty ? nil : herculesBranch(slug, prefix: branchPrefix)
    }
}
