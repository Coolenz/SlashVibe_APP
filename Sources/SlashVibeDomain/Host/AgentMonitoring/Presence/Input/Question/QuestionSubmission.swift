/// The user's validated submission for one question request.
///
/// A sync question (`.toolActivity` anchor) must cover all questions in one submission; an async question
/// (`.assistantMessage` anchor) may carry only the questions the user actually answered — empty answers are never
/// reported, to avoid overwriting answers the source side has already submitted (for the same question the last submission wins).
public struct QuestionSubmission: Sendable, Equatable {
    public enum ValidationError: Error, Sendable, Equatable {
        case writeBackUnavailable
        case emptySubmission
        case duplicateAnswer(QuestionID)
        case unexpectedAnswer(QuestionID)
        case missingAnswer(QuestionID)
        case invalidAnswer(QuestionID, QuestionAnswer.ValidationError)
    }

    public let requestID: UserInputID

    /// Order is consistent with the current QuestionPrompt.questions (for async questions it may be a subsequence of them).
    public let answers: [QuestionAnswer]

    public init(
        request: QuestionRequest,
        answers: [QuestionAnswer]
    ) throws {
        guard request.responseCapability == .writeBack else {
            throw ValidationError.writeBackUnavailable
        }

        let expectedIDs = Set(request.prompt.questions.map(\.id))
        var answersByID: [QuestionID: QuestionAnswer] = [:]

        for answer in answers {
            guard expectedIDs.contains(answer.questionID) else {
                throw ValidationError.unexpectedAnswer(answer.questionID)
            }
            guard answersByID.updateValue(answer, forKey: answer.questionID) == nil else {
                throw ValidationError.duplicateAnswer(answer.questionID)
            }
        }

        var validatedAnswers: [QuestionAnswer] = []
        validatedAnswers.reserveCapacity(request.prompt.questions.count)

        for question in request.prompt.questions {
            guard let answer = answersByID[question.id] else {
                // Async questions allow partial submission (only the filled-in questions); sync questions still require the whole set.
                if case .assistantMessage = request.anchor {
                    continue
                }
                throw ValidationError.missingAnswer(question.id)
            }
            do {
                validatedAnswers.append(
                    try QuestionAnswer(question: question, value: answer.value)
                )
            } catch let error as QuestionAnswer.ValidationError {
                throw ValidationError.invalidAnswer(question.id, error)
            }
        }

        guard !validatedAnswers.isEmpty else {
            throw ValidationError.emptySubmission
        }

        self.requestID = request.id
        self.answers = validatedAnswers
    }
}
