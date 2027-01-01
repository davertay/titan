import Foundation
import Store
import Testing

@testable import Design

@Suite("Workflow name suggestion")
struct WorkflowNameSuggestionTests {
    private static let summary = "# Human-readable PR branch naming\n\nGitHub issue #216."

    @Test
    func parsesBothSentinelsFromTheClosingMessage() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: """
                A contained change — carve it straight from here.

                <!-- workflow_title: PR branch names -->
                <!-- workflow_slug: pr-branch-names -->
                <!-- prd_recommended: false -->
                """,
            summary: Self.summary
        )

        #expect(suggestion == WorkflowNameSuggestion(title: "PR branch names", slug: "pr-branch-names"))
    }

    @Test
    func matchesLeniently() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: """
                <!--Workflow_Title = PR branch names-->
                <!-- WORKFLOW_SLUG= pr-branches -->
                """,
            summary: nil
        )

        #expect(suggestion == WorkflowNameSuggestion(title: "PR branch names", slug: "pr-branches"))
    }

    @Test
    func aMissingTitleFallsBackToTheSummaryHeading() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: "<!-- workflow_slug: pr-branches -->\n<!-- prd_recommended: false -->",
            summary: "```sh\n# not a heading\n```\n\n" + Self.summary
        )

        #expect(suggestion == WorkflowNameSuggestion(title: "Human-readable PR branch naming", slug: "pr-branches"))
    }

    @Test
    func aMissingSlugFallsBackToTheSlugifiedTitle() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: "<!-- workflow_title: Human-readable PR branch naming! -->",
            summary: nil
        )

        #expect(
            suggestion == WorkflowNameSuggestion(
                title: "Human-readable PR branch naming!", slug: "human-readable-pr-branch-naming"
            )
        )
    }

    @Test
    func neitherSentinelFallsBackToTheHeadingForBoth() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: "<!-- prd_recommended: true -->",
            summary: Self.summary
        )

        #expect(
            suggestion == WorkflowNameSuggestion(
                title: "Human-readable PR branch naming", slug: "human-readable-pr-branch-naming"
            )
        )
    }

    @Test
    func anUncleanSlugIsNormalised() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: """
                <!-- workflow_title: PR branch names -->
                <!-- workflow_slug: Hercules/PR Branch_Names! -->
                """,
            summary: nil
        )

        #expect(suggestion?.slug == "hercules-pr-branch-names")
    }

    @Test
    func aSlugThatNormalisesToNothingFallsBackToTheTitle() {
        let suggestion = WorkflowNameSuggestion(
            closingMessage: "<!-- workflow_title: PR branch names -->\n<!-- workflow_slug: !!! -->",
            summary: nil
        )

        #expect(suggestion?.slug == "pr-branch-names")
    }

    @Test
    func noTitleAnywhereSuggestsNothing() {
        #expect(WorkflowNameSuggestion(closingMessage: "<!-- prd_recommended: true -->", summary: "No heading.") == nil)
        #expect(WorkflowNameSuggestion(closingMessage: nil, summary: nil) == nil)
    }
}
