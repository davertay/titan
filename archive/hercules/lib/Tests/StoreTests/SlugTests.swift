import Dependencies
import Foundation
import Testing

@testable import Store

@Suite("slugify")
struct SlugTests {
    @Test func turnsATitleIntoASlug() {
        #expect(slugify("Human-readable PR branch naming!") == "human-readable-pr-branch-naming")
    }

    @Test func foldsDiacriticsToASCII() {
        #expect(slugify("Crème brûlée à la Señor Müller") == "creme-brulee-a-la-senor-muller")
    }

    @Test func collapsesRunsOfPunctuationAndWhitespace() {
        #expect(slugify("fix:   the\t\nparser -- (again) / v2.0") == "fix-the-parser-again-v2-0")
    }

    @Test func trimsLeadingAndTrailingJunk() {
        #expect(slugify("  --**Add settings**--  ") == "add-settings")
    }

    @Test func leavesAValidSlugUnchanged() {
        #expect(slugify("human-readable-pr-branches") == "human-readable-pr-branches")
    }

    @Test func cutsAtTheLastHyphenBeforeTheLimit() {
        // The limit falls inside "india", so the cut drops back to the end of "hotel".
        let title = "alpha bravo charlie delta echo foxtrot golf hotel india juliet"
        let slug = slugify(title)
        #expect(slug == "alpha-bravo-charlie-delta-echo-foxtrot-golf-hotel")
        #expect(slug.count <= slugMaxLength)
    }

    @Test func keepsAWordEndingExactlyAtTheLimit() {
        let fifty = String(repeating: "a", count: 45) + "-bcde"
        #expect(slugify(fifty + " more") == fifty)
    }

    @Test func hardCutsASingleWordLongerThanTheLimit() {
        #expect(slugify(String(repeating: "x", count: 60)) == String(repeating: "x", count: 50))
    }

    @Test func slugifiesToEmpty() {
        #expect(slugify("") == "")
        #expect(slugify("   ") == "")
        #expect(slugify("!!! — ???") == "")
        #expect(slugify("日本語") == "")
    }
}

@Suite("Workflow branch names")
struct WorkflowBranchTests {
    private static func row(title: String = "", slug: String = "", branchPrefix: String = defaultBranchPrefix) -> WorkflowRow {
        WorkflowRow(
            id: UUID(0), title: title, slug: slug, branchPrefix: branchPrefix, createdAt: Date(), updatedAt: Date()
        )
    }

    @Test func theShortIDIsTheIdsFirstEightHexDigitsLowercased() {
        #expect(shortID(for: UUID(uuidString: "9985A98A-E468-45F0-A1FF-8CD6FB116D8B")!) == "9985a98a")
    }

    @Test func theOriginalBranchIsTheShortIDUnderThePrefix() {
        let id = UUID(uuidString: "9985A98A-E468-45F0-A1FF-8CD6FB116D8B")!
        #expect(originalBranch(for: id, prefix: "hercules") == "hercules/9985a98a")
        #expect(originalBranch(for: id, prefix: "me/wip") == "me/wip/9985a98a")
    }

    @Test func theRowsCreatedBranchIsUnderItsOwnPrefix() {
        #expect(Self.row().createdBranch == "hercules/00000000")
        #expect(Self.row(branchPrefix: "dt").createdBranch == "dt/00000000")
    }

    @Test func theSlugNamesTheBranch() {
        #expect(Self.row(title: "Export reports", slug: "csv-export").sluggedBranch == "hercules/csv-export")
        #expect(Self.row(slug: "csv-export", branchPrefix: "dt").sluggedBranch == "dt/csv-export")
    }

    @Test func withoutASlugTheTitleNamesTheBranch() {
        #expect(Self.row(title: "Export reports!").sluggedBranch == "hercules/export-reports")
    }

    @Test func withNeitherThereIsNoName() {
        #expect(Self.row().sluggedBranch == nil)
        #expect(Self.row(title: "!!!").sluggedBranch == nil)
    }
}

@Suite("Branch prefix")
struct BranchPrefixTests {
    @Test func blankFallsBackToHercules() {
        #expect(normalizedBranchPrefix(nil) == "hercules")
        #expect(normalizedBranchPrefix("") == "hercules")
        #expect(normalizedBranchPrefix(" / ") == "hercules")
        #expect(normalizedBranchPrefix("!!!") == "hercules")
    }

    @Test func aValidPrefixIsKept() {
        #expect(normalizedBranchPrefix("dt") == "dt")
        #expect(normalizedBranchPrefix("users/dt") == "users/dt")
    }

    @Test func eachPartIsSlugifiedAndEmptyPartsDropped() {
        #expect(normalizedBranchPrefix(" /Dave's Work//WIP/ ") == "dave-s-work/wip")
    }
}
