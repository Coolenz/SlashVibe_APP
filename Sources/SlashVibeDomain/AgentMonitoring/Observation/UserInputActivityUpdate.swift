/// An update reported by a source for the same approval / question request.
public enum UserInputActivityUpdate: Sendable, Equatable, Codable {
    /// The request is discovered for the first time, or the prompt / response capability is filled in through repeated observation.
    case requested(UserInputRequestObservation)

    /// The source reports that the request has been resolved; the cause may be the user acting in the original agent,
    /// or a source confirmation received after SlashVibe writeback.
    case resolved(UserInputResolutionObservation)

    /// Accumulation of per-question answers for async questions: the source's answer message (marker envelope) or optimistic
    /// bookkeeping after a successful submission on the island. If only some questions are covered the request stays pending; the card is closed only once every question has an answer.
    case questionAnswers(QuestionAnswersObservation)
}
