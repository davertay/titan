import ACP
import Agent
import Foundation
import Store
import Testing

@testable import Chat
@testable import IssueMCP

/// What a call to one of Hercules' own tools reads as, in both transcript modes, and its icon.
@MainActor
@Suite("Hercules tool reading")
struct HerculesToolReadingTests {
    nonisolated static let now = Date()

    nonisolated static func call(
        _ tool: String, status: ToolCallStatus = .completed, rawInput: String? = nil, output: String = ""
    ) -> TranscriptToolCall {
        let row = ToolCallRow(
            id: UUID(), turnID: UUID(), position: 0, toolCallID: "call-0", title: "mcp__hercules__\(tool)",
            status: status.rawValue, rawInput: rawInput, createdAt: now, updatedAt: now
        )
        return TranscriptToolCall(row: row, output: output)
    }

    nonisolated static func json(_ value: some Encodable) throws -> String {
        String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
    }

    nonisolated static let createInput = #"{"number":7,"title":"Fold the work","body":"…","dependencies":[2]}"#
    nonisolated static let proposeInput = #"{"title":"Cover the fallback","body":"…"}"#

    @Test("create_issue reads by its status", arguments: [
        (ToolCallStatus.pending, "Creating Issue #7 — Fold the work"),
        (.inProgress, "Creating Issue #7 — Fold the work"),
        (.completed, "Created Issue #7 — Fold the work"),
        (.failed, "Couldn't create Issue #7 — Fold the work"),
    ])
    func createIssue(status: ToolCallStatus, text: String) {
        let call = Self.call("create_issue", status: status, rawInput: Self.createInput, output: "Created Issue #7.")
        #expect(call.herculesReading == HerculesToolReading(text: text, symbolName: "plus.square"))
        #expect(call.lineText == text)
    }

    @Test("propose_issue reads by its status, its number from the output once completed", arguments: [
        (ToolCallStatus.pending, "", "Proposing Issue — Cover the fallback"),
        (.inProgress, "", "Proposing Issue — Cover the fallback"),
        (.completed, "Proposed Issue #12.", "Proposed Issue #12 — Cover the fallback"),
        (.failed, "propose_issue failed: locked", "Couldn't propose Issue — Cover the fallback"),
    ])
    func proposeIssue(status: ToolCallStatus, output: String, text: String) {
        let call = Self.call("propose_issue", status: status, rawInput: Self.proposeInput, output: output)
        #expect(call.herculesReading == HerculesToolReading(text: text, symbolName: "lightbulb"))
        #expect(call.lineText == text)
    }

    nonisolated static let storageInput = #"{"questions":[{"header":"Storage","question":"Where?","options":[{"label":"SQLite","description":"A database"},{"label":"Flat file","description":"One blob"}]}]}"#
    nonisolated static let severalInput = #"{"questions":[{"header":"Sync","question":"Offline edits?","multiSelect":true,"options":[{"label":"Last write wins","description":""},{"label":"Keep both","description":""}]},{"header":"Scope","question":"Anything else?"}]}"#
    nonisolated static let cancelledOutput = "ask_user cancelled: the user dismissed the question without answering."

    @Test("A pending ask_user call reads as asking its headers, joined when there are several", arguments: [
        ToolCallStatus.pending, .inProgress,
    ])
    func askUserPending(status: ToolCallStatus) {
        let one = Self.call("ask_user", status: status, rawInput: Self.storageInput)
        #expect(one.herculesReading == HerculesToolReading(text: "Asking: Storage", symbolName: "questionmark.bubble"))
        #expect(one.answeredQuestions == nil)
        let several = Self.call("ask_user", status: status, rawInput: Self.severalInput)
        #expect(several.lineText == "Asking: Sync, Scope")
    }

    @Test("A cancelled ask_user call reads as dismissed, its output fenced or not", arguments: [
        cancelledOutput, "```\n\(cancelledOutput)\n```",
    ])
    func askUserCancelled(output: String) {
        let call = Self.call("ask_user", status: .failed, rawInput: Self.severalInput, output: output)
        #expect(call.herculesReading == HerculesToolReading(
            text: "Question dismissed: Sync, Scope", symbolName: "questionmark.bubble"
        ))
        #expect(call.answeredQuestions == nil)
    }

    @Test("An answered ask_user call reads as its question and answer, not a line")
    func askUserAnswered() throws {
        let call = Self.call(
            "ask_user", rawInput: Self.storageInput,
            output: #"{"answers":[{"header":"Storage","note":"with WAL on","selected":["SQLite"]}]}"#
        )
        let answered = try #require(call.answeredQuestions)
        #expect(answered.map(\.question.header) == ["Storage"])
        #expect(answered.map(\.question.options.count) == [2])
        #expect(answered.map(\.answer) == [QuestionAnswer(header: "Storage", selected: ["SQLite"], note: "with WAL on")])
        #expect(call.herculesReading == nil)
    }

    @Test("Several questions in one call are each matched to their answer by header")
    func askUserSeveral() throws {
        let call = Self.call(
            "ask_user", rawInput: Self.severalInput,
            output: #"{"answers":[{"header":"Scope","note":"No.","selected":[]},{"header":"Sync","selected":["Last write wins","Keep both"]}]}"#
        )
        let answered = try #require(call.answeredQuestions)
        #expect(answered.map(\.question.header) == ["Sync", "Scope"])
        #expect(answered.map(\.answer) == [
            QuestionAnswer(header: "Sync", selected: ["Last write wins", "Keep both"]),
            QuestionAnswer(header: "Scope", selected: [], note: "No."),
        ])
    }

    @Test("A note-only answer has nothing selected and the note")
    func askUserNoteOnly() throws {
        let call = Self.call(
            "ask_user", rawInput: Self.storageInput,
            output: #"{"answers":[{"header":"Storage","note":"Whatever the app uses already.","selected":[]}]}"#
        )
        let answer = try #require(call.answeredQuestions?.first?.answer)
        #expect(answer.selected.isEmpty)
        #expect(answer.note == "Whatever the app uses already.")
    }

    @Test("An ask_user call that can't be read keeps the generic line and isn't answered", arguments: [
        call("ask_user", rawInput: #"{"questions":[]}"#, output: #"{"answers":[]}"#),
        call("ask_user", status: .inProgress, rawInput: "not json"),
        call("ask_user", rawInput: #"{"questions":[{"header":"Storage"}]}"#, output: #"{"answers":[]}"#),
        call("ask_user", rawInput: storageInput, output: "Sure."),
        call("ask_user", rawInput: storageInput, output: #"{"answers":[{"header":"Other","selected":["SQLite"]}]}"#),
        call("ask_user", status: .failed, rawInput: storageInput, output: "ask_user failed: keyNotFound"),
        call("ask_user", status: .unknown("cancelled"), rawInput: storageInput, output: cancelledOutput),
    ])
    func askUserFallback(call: TranscriptToolCall) {
        #expect(call.herculesReading == nil)
        #expect(call.answeredQuestions == nil)
        #expect(call.lineText == call.row.title)
    }

    @Test("Only ask_user calls are answered questions")
    func answeredOnlyAskUser() {
        let call = Self.call(
            "create_issue", rawInput: Self.storageInput, output: #"{"answers":[{"header":"Storage","selected":[]}]}"#
        )
        #expect(call.answeredQuestions == nil)
    }

    @Test("submit_review, write_artifact and load_skill read the same whatever the status", arguments: [
        ToolCallStatus.pending, .inProgress, .completed, .failed,
    ])
    func statusFree(status: ToolCallStatus) {
        let review = Self.call(
            "submit_review", status: status, rawInput: ###"{"summary":"## Standards\n\nNo findings."}"###
        )
        #expect(review.herculesReading == HerculesToolReading(
            text: "Submitted review — Standards", symbolName: "checkmark.seal"
        ))
        let artifact = Self.call(
            "write_artifact", status: status, rawInput: ###"{"markdown":"# Design Summary\n\n## Context"}"###
        )
        #expect(artifact.herculesReading == HerculesToolReading(
            text: "Wrote Design Summary", symbolName: "doc.richtext"
        ))
        let skill = Self.call("load_skill", status: status)
        #expect(skill.herculesReading == HerculesToolReading(text: "Loaded Skill", symbolName: "book"))
    }

    @Test("A Hercules tool takes its icon from its reading, not its kind")
    func icon() {
        #expect(ToolCallLine.symbolName(for: Self.call("load_skill")) == "book")
        #expect(ToolCallLine.symbolName(for: Self.call("ask_user")) == "wrench.and.screwdriver")
    }

    @Test("The heading is the first ATX heading, its #s and whitespace stripped")
    func heading() {
        #expect(HerculesToolReading.heading(of: "Intro\n\n###   Findings  \n# Later") == "Findings")
        #expect(HerculesToolReading.heading(of: "  ## Indented") == "Indented")
        #expect(HerculesToolReading.heading(of: "#hashtag\n#\n## Real") == "Real")
    }

    @Test("Without a heading it is the first non-empty line")
    func headingFallsBackToFirstLine() {
        #expect(HerculesToolReading.heading(of: "\n  \n  No findings.  \nSecond") == "No findings.")
        #expect(HerculesToolReading.heading(of: "#hashtag") == "#hashtag")
    }

    @Test("Empty markdown has no heading, and its call keeps the generic line")
    func emptyMarkdown() {
        #expect(HerculesToolReading.heading(of: "") == nil)
        #expect(HerculesToolReading.heading(of: " \n\t\n") == nil)
        #expect(Self.call("write_artifact", rawInput: #"{"markdown":""}"#).herculesReading == nil)
        #expect(Self.call("submit_review", rawInput: #"{"summary":"  \n"}"#).herculesReading == nil)
    }

    @Test("Anything that can't be read keeps the generic line", arguments: [
        call("create_issue"),
        call("create_issue", rawInput: "not json"),
        call("create_issue", rawInput: #"{"number":"seven","title":"Fold the work"}"#),
        call("create_issue", status: .unknown("cancelled"), rawInput: createInput),
        call("propose_issue", rawInput: #"{"body":"…"}"#),
        call("propose_issue", rawInput: proposeInput, output: "Created the proposal."),
        call("submit_review", rawInput: ###"{"markdown":"# Wrong field"}"###),
        call("write_artifact"),
        call("ask_user", rawInput: #"{"questions":[]}"#),
        call("read_artifact"),
    ])
    func fallback(call: TranscriptToolCall) {
        #expect(call.herculesReading == nil)
        #expect(call.lineText == call.row.title)
    }

    @Test("A title that isn't a Hercules tool's keeps the generic line")
    func otherTitles() {
        for title in ["create_issue", "mcp__other__create_issue", "mcp__hercules__create_issue_v2", "Read README.md"] {
            let row = ToolCallRow(
                id: UUID(), turnID: UUID(), position: 0, toolCallID: "call-0", title: title, status: "completed",
                rawInput: Self.createInput, createdAt: Self.now, updatedAt: Self.now
            )
            let call = TranscriptToolCall(row: row, output: "")
            #expect(call.herculesReading == nil)
            #expect(call.lineText == title)
        }
    }

    /// Fails when a change to IssueMCP's argument types or result texts would change what the chat reads.
    @Test("Chat's decoders read IssueMCP's real arguments and results")
    func schemaGuard() throws {
        let create = try Self.json(CreateIssueArguments(number: 3, title: "Split the fold", body: "…"))
        #expect(Self.call("create_issue", rawInput: create).lineText == "Created Issue #3 — Split the fold")

        let propose = try Self.json(ProposeIssueArguments(title: "Truncate titles", body: "…"))
        #expect(
            Self.call("propose_issue", rawInput: propose, output: HerculesMCP.proposedIssueText(number: 12)).lineText
                == "Proposed Issue #12 — Truncate titles"
        )

        let review = try Self.json(SubmitReviewArguments(summary: "# Spec review\n\nAll met."))
        #expect(Self.call("submit_review", rawInput: review).lineText == "Submitted review — Spec review")

        let artifact = try Self.json(WriteArtifactArguments(markdown: "# Design Summary\n\nBody"))
        #expect(Self.call("write_artifact", rawInput: artifact).lineText == "Wrote Design Summary")

        let questions = [
            Question(
                header: "Storage", question: "Where?", multiSelect: true,
                options: [Question.Option(label: "SQLite", description: "A database")]
            ),
            Question(header: "Anything else", question: "Missed anything?"),
        ]
        let ask = try Self.json(AskUserArguments(questions: questions))
        #expect(Self.call("ask_user", status: .inProgress, rawInput: ask).lineText == "Asking: Storage, Anything else")
        #expect(
            Self.call("ask_user", status: .failed, rawInput: ask, output: askUserCancelledText).lineText
                == "Question dismissed: Storage, Anything else"
        )
        let answers = [
            QuestionAnswer(header: "Storage", selected: ["SQLite"], note: "with WAL"),
            QuestionAnswer(header: "Anything else", selected: [], note: "No."),
        ]
        let payload = try askUserPayloadText(answers)
        #expect(
            Self.call("ask_user", rawInput: ask, output: payload).answeredQuestions
                == zip(questions, answers).map(AnsweredQuestion.init)
        )
    }
}
