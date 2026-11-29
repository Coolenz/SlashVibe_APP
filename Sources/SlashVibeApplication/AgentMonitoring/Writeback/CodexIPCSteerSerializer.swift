import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Async-question answer translation for the Codex IPC lane — domain submission → steer marker envelope.
///
/// Envelope contract (`CodexAsyncQuestionParser` is the codec authority):
/// the submission only carries the questions the user actually answered (partial submission is valid), and never carries empty answers — an empty answer
/// would wipe the answer already submitted on the source side under "later submission overwrites earlier".
public enum CodexIPCSteerSerializer {

    /// Return the marker envelope text; returns nil if the submission is empty (in theory blocked by Domain validation).
    static func envelopeText(
        _ submission: QuestionSubmission,
        route: CodexIPCSteerRoute
    ) -> String? {
        var answers: [CodexAsyncQuestionParser.EnvelopeAnswer] = []
        for answer in submission.answers {
            guard let text = answerText(answer) else { continue }
            let questionKey = answer.questionID.questionKey
            answers.append(
                CodexAsyncQuestionParser.EnvelopeAnswer(
                    questionKey: questionKey,
                    question: route.questionText(questionKey: questionKey),
                    answer: text
                )
            )
        }
        guard !answers.isEmpty else { return nil }
        return CodexAsyncQuestionParser.envelopeText(answers)
    }

    /// Single-question answer → envelope answer text.
    /// A freeform option (synthesized on the rollout parse side, optionKey ==
    /// `CodexAsyncQuestionParser.freeformOptionKey`) takes the user's input text; an ordinary option takes
    /// the label (currently the rollout parse gives optionKey == label).
    static func answerText(_ answer: QuestionAnswer) -> String? {
        switch answer.value {
        case .text(let text):
            return text
        case .singleChoice(let optionID, let freeformText):
            if optionID.optionKey == CodexAsyncQuestionParser.freeformOptionKey {
                return freeformText
            }
            if let freeformText, !freeformText.isEmpty {
                return "\(optionID.optionKey) \(freeformText)"
            }
            return optionID.optionKey
        case .multipleChoice(let optionIDs, let freeformText):
            var labels = optionIDs.map(\.optionKey)
            if let freeformText, !freeformText.isEmpty {
                labels.append(freeformText)
            }
            return labels.joined(separator: " ")
        }
    }

    /// Same-source translation receipt: the answered list (Domain vocabulary) translated with the same `answerText` as
    /// `envelopeText` — the write-back port hands it to the coordination layer for optimistic bookkeeping, and the real persisted marker that arrives later
    /// merges idempotently with the same value as the optimistic text, producing no same-priority conflict.
    static func answeredQuestions(
        _ submission: QuestionSubmission
    ) -> [QuestionAnswersObservation.Answer] {
        submission.answers.compactMap { answer in
            guard let text = answerText(answer), !text.isEmpty else { return nil }
            return QuestionAnswersObservation.Answer(
                questionKey: answer.questionID.questionKey,
                answer: text
            )
        }
    }
}
