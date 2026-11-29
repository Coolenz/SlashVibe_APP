import Foundation

/// An ordered set of questions provided by the source, not yet bound to a canonical UserInputID.
public struct QuestionPromptObservation: Sendable, Equatable, Codable {
    public let context: String?
    public let questions: [QuestionItemObservation]

    public init(
        context: String? = nil,
        questions: [QuestionItemObservation]
    ) {
        precondition(
            context?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
            "context must be nil or contain visible text"
        )
        precondition(
            !questions.isEmpty,
            "question prompt observation requires at least one question"
        )
        precondition(
            Set(questions.map(\.questionKey)).count == questions.count,
            "question prompt observation cannot contain duplicate question keys"
        )

        self.context = context
        self.questions = questions
    }
}
