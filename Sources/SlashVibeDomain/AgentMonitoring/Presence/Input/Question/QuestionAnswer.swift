import Foundation

/// The user's validated answer to one QuestionItem.
public struct QuestionAnswer: Sendable, Equatable {
    public enum ValidationError: Error, Sendable, Equatable {
        case answerModeMismatch
        case emptyText
        case emptySelection
        case unknownOption(QuestionOptionID)
        case freeformTextRequired
        case unexpectedFreeformText
    }

    public let questionID: QuestionID
    public let value: QuestionAnswerValue

    public init(
        question: QuestionItem,
        value: QuestionAnswerValue
    ) throws {
        try Self.validate(value, for: question)
        self.questionID = question.id
        self.value = value
    }

    private static func validate(
        _ value: QuestionAnswerValue,
        for question: QuestionItem
    ) throws {
        switch (question.answerMode, value) {
        case (.freeText, .text(let text)):
            guard hasContent(text) else { throw ValidationError.emptyText }

        case (.singleChoice(let options), .singleChoice(let optionID, let freeformText)):
            guard let option = options.first(where: { $0.id == optionID }) else {
                throw ValidationError.unknownOption(optionID)
            }
            try validateFreeformText(freeformText, selectedOptions: [option])

        case (.multipleChoice(let options), .multipleChoice(let optionIDs, let freeformText)):
            guard !optionIDs.isEmpty else { throw ValidationError.emptySelection }
            let optionsByID = Dictionary(uniqueKeysWithValues: options.map { ($0.id, $0) })
            var selectedOptions: [QuestionOption] = []
            for optionID in optionIDs {
                guard let option = optionsByID[optionID] else {
                    throw ValidationError.unknownOption(optionID)
                }
                selectedOptions.append(option)
            }
            try validateFreeformText(freeformText, selectedOptions: selectedOptions)

        default:
            throw ValidationError.answerModeMismatch
        }
    }

    private static func validateFreeformText(
        _ text: String?,
        selectedOptions: [QuestionOption]
    ) throws {
        let requiresFreeform = selectedOptions.contains(where: \.allowsFreeform)
        if requiresFreeform {
            guard let text, hasContent(text) else {
                throw ValidationError.freeformTextRequired
            }
        } else if text != nil {
            throw ValidationError.unexpectedFreeformText
        }
    }

    private static func hasContent(_ text: String) -> Bool {
        !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }
}
