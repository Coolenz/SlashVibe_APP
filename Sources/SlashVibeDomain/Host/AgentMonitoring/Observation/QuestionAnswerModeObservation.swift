/// How a single question can be answered, as provided by the source; canonical QuestionOptionIDs are not yet generated for the options.
public enum QuestionAnswerModeObservation: Sendable, Equatable, Codable {
    case freeText
    case singleChoice(options: [QuestionOptionObservation])
    case multipleChoice(options: [QuestionOptionObservation])
}
