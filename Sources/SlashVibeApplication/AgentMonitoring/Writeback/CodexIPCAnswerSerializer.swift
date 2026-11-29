import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Answer translation for the Codex IPC lane — domain submission → follower write-back answers.
///
/// Write-back payload convention (verified on a real device):
/// `answers` key = codex question id (== questionKey), value = array of the selected option
/// **labels** (the text itself for freeText questions). The submission only carries the optionKey
/// (currently the rollout parse gives optionKey == label), and labels are restored via `CodexIPCQuestionRoute`.
public enum CodexIPCAnswerSerializer {

    static func translate(
        _ submission: QuestionSubmission,
        route: CodexIPCQuestionRoute
    ) -> [String: [String]] {
        var answers: [String: [String]] = [:]
        for answer in submission.answers {
            let questionKey = answer.questionID.questionKey
            switch answer.value {
            case .text(let text):
                answers[questionKey] = [text]

            case .singleChoice(let optionID, let freeformText):
                var labels = [
                    route.answerLabel(optionKey: optionID.optionKey, questionKey: questionKey)
                ]
                // Codex questions currently do not allow freeform (the rollout parse always gives allowsFreeform false),
                // so a non-empty freeform is contract drift: keep the user input, appended after the label and not discarded.
                if let freeformText, !freeformText.isEmpty {
                    labels.append(freeformText)
                }
                answers[questionKey] = labels

            case .multipleChoice(let optionIDs, let freeformText):
                var labels = optionIDs.map { optionID in
                    route.answerLabel(optionKey: optionID.optionKey, questionKey: questionKey)
                }
                if let freeformText, !freeformText.isEmpty {
                    labels.append(freeformText)
                }
                answers[questionKey] = labels
            }
        }
        return answers
    }
}
