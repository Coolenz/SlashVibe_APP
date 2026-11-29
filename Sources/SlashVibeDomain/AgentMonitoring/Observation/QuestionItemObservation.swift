import Foundation

/// A single question provided by the source, not yet bound to a canonical QuestionID.
public struct QuestionItemObservation: Sendable, Equatable, Codable {
    public let questionKey: String
    public let header: String?
    public let text: String
    public let answerMode: QuestionAnswerModeObservation

    public init(
        questionKey: String,
        header: String? = nil,
        text: String,
        answerMode: QuestionAnswerModeObservation
    ) {
        precondition(!questionKey.isEmpty, "questionKey must not be empty")
        precondition(
            header?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "header must be nil or contain visible text"
        )
        precondition(
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
            "question text must contain visible text"
        )

        switch answerMode {
        case .freeText:
            break

        case .singleChoice(let options), .multipleChoice(let options):
            precondition(!options.isEmpty, "choice questions require options")
            precondition(
                Set(options.map(\.optionKey)).count == options.count,
                "choice questions cannot contain duplicate option keys"
            )
            precondition(
                options.filter(\.allowsFreeform).count <= 1,
                "a question can contain at most one freeform option"
            )
        }

        self.questionKey = questionKey
        self.header = header
        self.text = text
        self.answerMode = answerMode
    }
}
