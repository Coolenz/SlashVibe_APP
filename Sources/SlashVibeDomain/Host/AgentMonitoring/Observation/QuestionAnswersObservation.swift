import Foundation

/// A batch of per-question answers reported by a source (or by optimistic bookkeeping on the island) for async questions.
///
/// The keys of `answers` are the async question's per-question keys (== the
/// `questionItemId` string in the desktop marker envelope), and the values are that question's answer text; for the same question, the last submission wins.
/// If only some questions are covered, the request stays pending; the card is closed by reduction only once every question has an answer.
public struct QuestionAnswersObservation: Sendable, Equatable, Codable {
    public struct Answer: Sendable, Equatable, Codable {
        public let questionKey: String
        public let answer: String

        public init(questionKey: String, answer: String) {
            precondition(!questionKey.isEmpty, "questionKey must not be empty")
            precondition(!answer.isEmpty, "answer text must not be empty")
            self.questionKey = questionKey
            self.answer = answer
        }
    }

    public let answers: [Answer]

    public init(answers: [Answer]) {
        precondition(!answers.isEmpty, "question answers observation requires at least one answer")
        precondition(
            Set(answers.map(\.questionKey)).count == answers.count,
            "question answers observation cannot contain duplicate question keys"
        )
        self.answers = answers
    }
}
