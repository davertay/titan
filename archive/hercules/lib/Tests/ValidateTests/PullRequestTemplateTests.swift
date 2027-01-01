import Testing

@testable import Validate

@Suite("PullRequestTemplate")
struct PullRequestTemplateTests {
    private static let prd = """
        # Export reports as CSV

        ## Problem Statement

        Users copy report tables by hand into spreadsheets.

        ## Summary

        Add a CSV export to every report.

        ### Scope

        Reports only, not dashboards.

        ## Solution

        A button on the report toolbar.
        """

    private static let designSummary = """
        # Report exports

        ## Goal

        Let users take report data elsewhere
        without retyping it.

        ## Decisions

        - CSV first.
        """

    @Test func thePRDIsTheSourceWhenItExists() {
        let template = PullRequestTemplate(
            prd: Self.prd,
            designSummary: Self.designSummary,
            workflowTitle: "",
            repoName: "widgets",
            issueTitles: ["Add the CSV writer", "Add the export button"],
            reviews: [
                .init(title: "Code Quality", summary: "Reads cleanly."),
                .init(title: "Security", summary: "No findings."),
            ]
        )

        #expect(template.title == "Export reports as CSV")
        #expect(template.body == """
            Add a CSV export to every report.

            ### Scope

            Reports only, not dashboards.

            ## Issues

            - Add the CSV writer
            - Add the export button

            ## Reviews

            ### Code Quality

            Reads cleanly.

            ### Security

            No findings.
            """)
    }

    @Test func theDesignSummaryIsTheSourceWithoutAPRD() {
        let template = PullRequestTemplate(
            prd: nil,
            designSummary: Self.designSummary,
            workflowTitle: "",
            repoName: "widgets",
            issueTitles: ["Add the CSV writer"],
            reviews: []
        )

        #expect(template.title == "Report exports")
        // No Summary section, so the opening paragraph; no reviews, so no Reviews section.
        #expect(template.body == """
            Let users take report data elsewhere
            without retyping it.

            ## Issues

            - Add the CSV writer
            """)
    }

    @Test func theWorkflowsTitleWinsOverTheDocumentsHeading() {
        let template = PullRequestTemplate(
            prd: Self.prd,
            designSummary: Self.designSummary,
            workflowTitle: "  CSV export for reports \n",
            repoName: "widgets",
            issueTitles: [],
            reviews: []
        )

        // Trimmed; the body still comes from the document.
        #expect(template.title == "CSV export for reports")
        #expect(template.body.hasPrefix("Add a CSV export to every report."))
    }

    @Test func aBlankWorkflowTitleFallsBackToTheDocumentsHeading() {
        let template = PullRequestTemplate(
            prd: nil,
            designSummary: Self.designSummary,
            workflowTitle: "   ",
            repoName: "widgets",
            issueTitles: [],
            reviews: []
        )

        #expect(template.title == "Report exports")
    }

    @Test func theTitleFallsBackToTheRepoNameWithoutAWorkflowTitleOrAHeading() {
        let template = PullRequestTemplate(
            prd: nil,
            designSummary: "## Goal\n\nShip it.\n",
            workflowTitle: "",
            repoName: "widgets",
            issueTitles: [],
            reviews: []
        )

        #expect(template.title == "widgets")
        #expect(template.body == "Ship it.")
    }

    @Test func aHashCommentInACodeBlockIsntAHeading() {
        let template = PullRequestTemplate(
            prd: nil,
            designSummary: "```sh\n# install it\nbrew install gh\n```\n\nThen run it.\n",
            workflowTitle: "",
            repoName: "widgets",
            issueTitles: [],
            reviews: []
        )

        #expect(template.title == "widgets")
    }

    @Test func withNoDocumentAtAllTheBodyIsTheIssuesAndReviews() {
        let template = PullRequestTemplate(
            prd: nil,
            designSummary: nil,
            workflowTitle: "",
            repoName: "widgets",
            issueTitles: ["Add the CSV writer"],
            reviews: [.init(title: "Security", summary: "No findings.")]
        )

        #expect(template.title == "widgets")
        #expect(template.body == """
            ## Issues

            - Add the CSV writer

            ## Reviews

            ### Security

            No findings.
            """)
    }
}
