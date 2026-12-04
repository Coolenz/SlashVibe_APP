/// A read-only projection of the unresolved user input requests within one turn.
///
/// requests keep first-appearance order, but the handling policy is not strictly FIFO:
/// approvals can be responded to in batch, while questions are still handled one by one in order of appearance.
/// The only mutable source of truth for a request is the UserInputActivity in TurnActivityLog.
public struct UserInputInbox: Sendable, Equatable {
    public let requests: [UserInputRequest]

    /// Per-question answered state of async questions (question ID → answer text); key = the question request ID.
    /// Only projects entries of pending requests; always empty for sync questions.
    public let questionAnswers: [UserInputID: [QuestionID: String]]

    public init(
        requests: [UserInputRequest] = [],
        questionAnswers: [UserInputID: [QuestionID: String]] = [:]
    ) {
        precondition(
            Set(requests.map(\.id)).count == requests.count,
            "UserInputInbox cannot contain duplicate request IDs"
        )
        self.requests = requests
        self.questionAnswers = questionAnswers
    }

    /// All pending approvals, keeping first-appearance order.
    public var pendingApprovals: [ApprovalRequest] {
        requests.compactMap {
            guard case .approval(let request) = $0 else { return nil }
            return request
        }
    }

    /// All pending plan approvals, keeping first-appearance order.
    public var pendingPlanApprovals: [PlanApprovalRequest] {
        requests.compactMap {
            guard case .planApproval(let request) = $0 else { return nil }
            return request
        }
    }

    /// All pending userActions (external-handling reminders), keeping first-appearance order.
    public var pendingUserActions: [UserActionRequest] {
        requests.compactMap {
            guard case .userAction(let request) = $0 else { return nil }
            return request
        }
    }

    /// The next question to show: **blocking anchors (sync questions) take priority**, message anchors (async questions, which can be
    /// answered later) come after; within the same group first-appearance order is kept. Questions are not answered in batch.
    public var nextQuestion: QuestionRequest? {
        pendingQuestionStates.first?.request
    }

    /// All pending questions, sorted blocking-first (sync questions first, async questions after).
    public var pendingQuestions: [QuestionRequest] {
        pendingQuestionStates.map(\.request)
    }

    /// Pending questions and their per-question answered state (when an async question is partially answered the card face distinguishes
    /// answered / pending; aligned with the native panel's per-question reconciliation of "show only unanswered questions").
    public struct PendingQuestion: Sendable, Equatable {
        public let request: QuestionRequest
        public let answeredQuestions: [QuestionID: String]
    }

    public var pendingQuestionStates: [PendingQuestion] {
        let all = requests.compactMap { request -> PendingQuestion? in
            guard case .question(let question) = request else { return nil }
            return PendingQuestion(
                request: question,
                answeredQuestions: questionAnswers[question.id] ?? [:]
            )
        }
        let sorted = all.filter { $0.request.anchor.isBlocking }
            + all.filter { !$0.request.anchor.isBlocking }
        return sorted
    }
}
