import Foundation

/// Question type of field 8. Plain text and open-on-Mac have no options, and swipe-right is open-on-Mac in both.
public enum TaskCardQuestionType: UInt8, Sendable, Equatable, Codable {
    case singleChoice = 1
    case multipleChoice = 2
    case freeText = 3
    case openOnMac = 4
}

/// Swipe-right meaning in field 8.
public enum TaskCardRightAction: UInt8, Sendable, Equatable, Codable {
    case nextQuestion = 1
    case submitGroup = 2
    case submitQuestion = 3
    case openOnMac = 4
}

/// Other text obtained from inline dictation: non-zero round and final transcription.
public struct TaskCardOtherDraft: Sendable, Equatable, Codable {
    public var round: UInt32
    public var text: String

    public init(round: UInt32, text: String) {
        precondition(round != 0, "The dictation round of an Other draft is non-zero")
        precondition(!text.isEmpty, "The text of an Other draft is non-empty")
        self.round = round
        self.text = text
    }
}

/// Selection delivered when returning to a question that has a saved draft; the bitmap is converted from the delivery order of the answer options.
public struct TaskCardWaitingDraft: Sendable, Equatable, Codable {
    /// Stable option ID; may reference only this question's answer options, and single-choice may have only one.
    public var selectedOptionIDs: Set<UInt64>
    /// Rounds and text are always present when Other is selected, and empty otherwise.
    public var other: TaskCardOtherDraft?

    public init(selectedOptionIDs: Set<UInt64>, other: TaskCardOtherDraft? = nil) {
        precondition(!selectedOptionIDs.isEmpty, "The draft bitmap is non-zero")
        self.selectedOptionIDs = selectedOptionIDs
        self.other = other
    }
}

/// Question-face description of field 8: question type, swipe-right meaning, whether going back to the previous question is possible, and the draft on entering this question.
/// The tail segment is omitted when there is no draft; `.hostHandoff` sends no draft or back bit.
public struct TaskCardWaitingPresentation: Sendable, Equatable, Codable {
    public var questionType: TaskCardQuestionType
    public var rightAction: TaskCardRightAction
    public var allowsPreviousQuestion: Bool
    public var draft: TaskCardWaitingDraft?

    public init(
        questionType: TaskCardQuestionType,
        rightAction: TaskCardRightAction,
        allowsPreviousQuestion: Bool = false,
        draft: TaskCardWaitingDraft? = nil
    ) {
        self.questionType = questionType
        self.rightAction = rightAction
        self.allowsPreviousQuestion = allowsPreviousQuestion
        self.draft = draft
    }
}
