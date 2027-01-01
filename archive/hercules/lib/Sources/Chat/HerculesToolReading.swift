import ACP
import Agent
import Foundation
import Store

/// What a call to one of Hercules' own MCP tools did, read from its title, status, input and output: the
/// text that replaces its raw `mcp__hercules__…` title, and its icon. `nil` for any other call, for an
/// answered `ask_user` call, which reads as its ``TranscriptToolCall/answeredQuestions`` instead, and
/// for a call whose input or output can't be decoded, so those keep the generic line.
struct HerculesToolReading: Equatable {
    let text: String
    let symbolName: String
}

extension HerculesToolReading {
    init?(_ call: TranscriptToolCall) {
        let prefix = "mcp__\(HerculesMCP.serverName)__"
        guard call.row.title.hasPrefix(prefix) else { return nil }
        let status = ToolCallStatus(rawValue: call.row.status)
        switch call.row.title.dropFirst(prefix.count) {
        case HerculesMCP.createIssueToolName:
            guard let input = Self.decode(CreateIssueInput.self, from: call.row.rawInput) else { return nil }
            let issue = "Issue #\(input.number) — \(input.title)"
            switch status {
            case .pending, .inProgress: text = "Creating \(issue)"
            case .completed: text = "Created \(issue)"
            case .failed: text = "Couldn't create \(issue)"
            case .unknown: return nil
            }
            symbolName = "plus.square"
        case HerculesMCP.proposeIssueToolName:
            guard let input = Self.decode(ProposeIssueInput.self, from: call.row.rawInput) else { return nil }
            switch status {
            case .pending, .inProgress: text = "Proposing Issue — \(input.title)"
            case .completed:
                guard let number = HerculesMCP.proposedIssueNumber(in: call.output) else { return nil }
                text = "Proposed Issue #\(number) — \(input.title)"
            case .failed: text = "Couldn't propose Issue — \(input.title)"
            case .unknown: return nil
            }
            symbolName = "lightbulb"
        case HerculesMCP.submitReviewToolName:
            guard let input = Self.decode(SubmitReviewInput.self, from: call.row.rawInput),
                  let heading = Self.heading(of: input.summary)
            else { return nil }
            text = "Submitted review — \(heading)"
            symbolName = "checkmark.seal"
        case HerculesMCP.writeArtifactToolName:
            guard let input = Self.decode(WriteArtifactInput.self, from: call.row.rawInput),
                  let heading = Self.heading(of: input.markdown)
            else { return nil }
            text = "Wrote \(heading)"
            symbolName = "doc.richtext"
        case HerculesMCP.loadSkillToolName:
            text = "Loaded Skill"
            symbolName = "book"
        case HerculesMCP.askUserToolName:
            guard let input = Self.decode(AskUserInput.self, from: call.row.rawInput), !input.questions.isEmpty
            else { return nil }
            let headers = input.questions.map(\.header).joined(separator: ", ")
            switch status {
            case .pending, .inProgress: text = "Asking: \(headers)"
            case .failed where Self.isCancelled(call.output): text = "Question dismissed: \(headers)"
            default: return nil
            }
            symbolName = "questionmark.bubble"
        default:
            return nil
        }
    }

    /// The markdown's first ATX heading with its `#`s and surrounding whitespace stripped, or failing
    /// that its first non-empty line; `nil` when it has neither.
    static func heading(of markdown: String) -> String? {
        let lines = markdown.split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }
        let heading = lines.lazy.compactMap { line -> String? in
            let hashes = line.prefix { $0 == "#" }
            let rest = line.dropFirst(hashes.count)
            guard (1...6).contains(hashes.count), rest.isEmpty || rest.first?.isWhitespace == true else {
                return nil
            }
            let text = rest.trimmingCharacters(in: .whitespaces)
            return text.isEmpty ? nil : text
        }.first
        return heading ?? lines.first { !$0.isEmpty }
    }

    /// Whether a failed `ask_user` call's output is IssueMCP's cancelled text, `ask_user cancelled: …`,
    /// which the agent's adapter may have fenced as code.
    private static func isCancelled(_ output: String) -> Bool {
        output.contains(HerculesMCP.askUserCancelledPrefix)
    }

    fileprivate static func decode<Input: Decodable>(_ type: Input.Type, from rawInput: String?) -> Input? {
        guard let rawInput else { return nil }
        return try? JSONDecoder().decode(type, from: Data(rawInput.utf8))
    }
}

/// One question an answered `ask_user` call asked, together with the user's answer to it.
struct AnsweredQuestion: Equatable {
    let question: Question
    let answer: QuestionAnswer
}

extension TranscriptToolCall {
    /// The questions a completed `ask_user` call asked, in order, each with the answer that came back
    /// under its `header`. `nil` for any other call, and for one whose input or output can't be decoded
    /// or leaves a question unanswered, so it keeps its line. An answered call renders as these instead
    /// of a tool line, so it has no ``herculesReading``.
    var answeredQuestions: [AnsweredQuestion]? {
        guard row.title == "mcp__\(HerculesMCP.serverName)__\(HerculesMCP.askUserToolName)",
              ToolCallStatus(rawValue: row.status) == .completed,
              let input = HerculesToolReading.decode(AskUserInput.self, from: row.rawInput),
              !input.questions.isEmpty,
              let output = HerculesToolReading.decode(AskUserOutput.self, from: output)
        else { return nil }
        let answers = Dictionary(output.answers.map { ($0.header, $0) }) { first, _ in first }
        let answered = input.questions.compactMap { question in
            answers[question.header].map { AnsweredQuestion(question: question, answer: $0) }
        }
        return answered.count == input.questions.count ? answered : nil
    }
}

// The fields of each tool's arguments the reading uses, decoded here rather than from IssueMCP so Chat
// needn't depend on it. ChatTests' schema guard checks they still read IssueMCP's real arguments.

private struct CreateIssueInput: Decodable {
    let number: Int
    let title: String
}

private struct ProposeIssueInput: Decodable {
    let title: String
}

private struct SubmitReviewInput: Decodable {
    let summary: String
}

private struct WriteArtifactInput: Decodable {
    let markdown: String
}

// `ask_user`'s questions and answers are Agent's own types, which Chat already depends on.

private struct AskUserInput: Decodable {
    let questions: [Question]
}

private struct AskUserOutput: Decodable {
    let answers: [QuestionAnswer]
}
