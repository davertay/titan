import Agent
import SwiftUI
import UISupport

/// An answered `ask_user` call: the live ``ChatQuestionCard`` frozen once answered, one section per
/// question. Each section is the question's header and text, then the answer as a quoted block, the
/// picked labels in bold and the note under them. Compact mode leaves out the options that weren't
/// picked; detail mode lists every option with the picked ones marked, and nothing raw besides, because
/// this already shows the whole call.
struct QuestionAnswerRow: View {
    let questions: [AnsweredQuestion]
    var mode: TranscriptMode = .compact

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ForEach(Array(questions.enumerated()), id: \.offset) { _, answered in
                section(answered)
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(.controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
    }

    private func section(_ answered: AnsweredQuestion) -> some View {
        let question = answered.question
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "questionmark.bubble")
                Text(question.header)
                    .fontWeight(.semibold)
            }
            .font(.caption)
            .foregroundStyle(.secondary)
            Text(question.question)
                .font(.callout)
                .textSelection(.enabled)
            if mode == .detail {
                ForEach(question.options, id: \.label) { option in
                    optionRow(
                        option, isSelected: answered.answer.selected.contains(option.label),
                        multiSelect: question.multiSelect
                    )
                }
            }
            answerQuote(answered.answer)
        }
    }

    /// An option as the card showed it, picked or not, no longer a control.
    private func optionRow(_ option: Question.Option, isSelected: Bool, multiSelect: Bool) -> some View {
        HStack(alignment: .top, spacing: 8) {
            Image(systemName: symbol(isSelected: isSelected, multiSelect: multiSelect))
                .foregroundStyle(isSelected ? Color.accentColor : .secondary)
            VStack(alignment: .leading, spacing: 2) {
                Text(option.label)
                    .font(.callout.weight(.medium))
                if !option.description.isEmpty {
                    Text(option.description)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(8)
        .background(
            isSelected ? Color.accentColor.opacity(0.12) : Color.clear,
            in: RoundedRectangle(cornerRadius: 8)
        )
    }

    /// The picked labels in bold, joined, then the note; just the note when nothing was picked.
    private func answerQuote(_ answer: QuestionAnswer) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if !answer.selected.isEmpty {
                Text(answer.selected.joined(separator: ", "))
                    .fontWeight(ChatTheme.strongWeight)
            }
            if let note = answer.note, !note.isEmpty {
                Text(note)
            }
        }
        .font(.callout)
        .textSelection(.enabled)
        .padding(.leading, 11)
        .overlay(alignment: .leading) {
            RoundedRectangle(cornerRadius: 1.5)
                .fill(Color.accentColor.opacity(0.6))
                .frame(width: 3)
        }
    }

    private func symbol(isSelected: Bool, multiSelect: Bool) -> String {
        switch (multiSelect, isSelected) {
        case (true, true): "checkmark.square.fill"
        case (true, false): "square"
        case (false, true): "largecircle.fill.circle"
        case (false, false): "circle"
        }
    }
}

#if DEBUG

/// Each answered call in ``PreviewData/asked`` as its row in `mode`.
private struct AnsweredPreview: View {
    let mode: TranscriptMode

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                ForEach(Array(PreviewData.shared.answeredQuestions.enumerated()), id: \.offset) { _, questions in
                    QuestionAnswerRow(questions: questions, mode: mode)
                }
            }
            .padding()
        }
        .frame(width: 520, height: 760)
    }
}

#Preview("One question, several, note only — compact") {
    AnsweredPreview(mode: .compact)
}

#Preview("One question, several, note only — detail") {
    AnsweredPreview(mode: .detail)
}

#endif
