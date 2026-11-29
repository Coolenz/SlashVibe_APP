import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Answer progress of one card: current question index, staged answers, and the draft sent down when entering this question.
/// A synchronous question is answered question by question by `cursor` and submitted as a whole group; an asynchronous question is submitted question by question, and `cursor` is computed from the unanswered items.
public struct ScreenQuestionProgress: Equatable {
    struct StagedAnswer: Equatable {
        let answer: QuestionAnswer
        /// The dictation round adopted when Other is chosen in the answer.
        let otherRound: UInt32?
    }

    var request: QuestionRequest
    var cursor: Int
    var stagedAnswers: [QuestionID: StagedAnswer]
    /// The draft sent down when entering the current question; continuing to change the answer on this question does not change it, and it is recomputed only on switching question.
    var draftShown: TaskCardWaitingDraft?
    /// The whole group has been handed upstream, waiting for the snapshot to observe the answers; duplicate submissions are blocked meanwhile.
    var submissionInFlight = false
}
