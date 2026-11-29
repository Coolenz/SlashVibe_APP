import Foundation

/// A user interaction activity the Agent initiates within one turn.
///
/// request is the sole source of truth for the request's content; when resolution is nil, the request is projected into
/// UserInputInbox. After resolution the activity stays in the turn history.
///
/// Async questions (`.assistantMessage` anchor) accumulate answers per question: `answeredQuestions` records the answered
/// questions (answer text, later overriding earlier), and a resolution is produced only **when all questions have answers**
/// — when partially answered the request stays pending, aligned with the native "submit what is filled in, unanswered ones can be added later".
public struct UserInputActivity: Sendable, Equatable, Identifiable {
    public private(set) var request: UserInputRequest
    public private(set) var resolution: UserInputResolution?

    /// Answered questions of an async question (question ID → answer text, later overriding earlier); always empty for sync questions.
    public private(set) var answeredQuestions: [QuestionID: String] = [:]

    public var id: UserInputID {
        request.id
    }

    public var activityID: TurnActivityID {
        id.activityID
    }

    public var requestedAt: Date {
        request.requestedAt
    }

    public var isPending: Bool {
        resolution == nil
    }

    public init(
        request: UserInputRequest,
        resolution: UserInputResolution? = nil,
        answeredQuestions: [QuestionID: String] = [:]
    ) {
        Self.validate(resolution, for: request.kind)
        self.request = request
        self.resolution = resolution
        self.answeredQuestions = answeredQuestions
    }

    /// Merge repeated or richer observations of the same request; a resolved request must not be revived by a late observation.
    public func merging(_ incoming: Self) -> Self {
        precondition(id == incoming.id, "cannot merge different user input activities")
        var mergedAnswers = answeredQuestions
        for (key, answer) in incoming.answeredQuestions where !answer.isEmpty {
            mergedAnswers[key] = answer
        }
        return Self(
            request: Self.mergeRequest(request, incoming.request),
            resolution: Self.mergeResolution(resolution, incoming.resolution),
            answeredQuestions: mergedAnswers
        )
    }

    /// Accumulate async-question answers per question (shared by optimistic bookkeeping on the island and the source's answer messages). When all questions have
    /// answers, the card is automatically closed with `.questionAnswered`. Returns whether this activity changed.
    @discardableResult
    public mutating func recordQuestionAnswers(
        _ answers: [QuestionID: String],
        at date: Date
    ) -> Bool {
        guard case .question(let question) = request else {
            preconditionFailure("recordQuestionAnswers requires a question request")
        }
        guard case .assistantMessage = question.anchor else {
            preconditionFailure("per-question answers only apply to assistantMessage-anchored questions")
        }
        let hasContent = { (text: String) in
            !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        }
        guard isPending else {
            // A resolved request still absorbs late answers for display, but does not change the resolution.
            let incoming = answers.filter { hasContent($0.value) }
            guard !incoming.isEmpty else { return false }
            let newKeys = incoming.keys.filter { answeredQuestions[$0] == nil }
            for (key, answer) in incoming {
                answeredQuestions[key] = answer
            }
            return !newKeys.isEmpty
        }

        var changed = false
        for (key, answer) in answers where hasContent(answer) {
            if answeredQuestions[key] != answer {
                answeredQuestions[key] = answer
                changed = true
            }
        }
        guard changed else { return false }

        let questionIDs = Set(question.prompt.questions.map(\.id))
        if questionIDs.isSubset(of: answeredQuestions.keys) {
            resolve(.questionAnswered(at: date))
        }
        return true
    }

    public mutating func resolve(_ resolution: UserInputResolution) {
        Self.validate(resolution, for: request.kind)
        self.resolution = Self.mergeResolution(self.resolution, resolution)
    }

    /// When Application has confirmed the original response route is invalid, explicitly revoke SlashVibe's writeback capability.
    ///
    /// An ordinary `.sourceOnly` observation is still handled via `merging(_:)`, and this method must not be called
    /// to override a `.writeBack` route that may still be valid. A later authoritative `.writeBack`
    /// observation can upgrade the capability again.
    @discardableResult
    public mutating func markResponseRouteUnavailable() -> Bool {
        guard isPending else {
            return false
        }

        switch request {
        case .approval(var approval):
            guard approval.responseCapability == .writeBack else {
                return false
            }
            approval.responseCapability = .sourceOnly
            request = .approval(approval)

        case .question(var question):
            guard question.responseCapability == .writeBack else {
                return false
            }
            question.responseCapability = .sourceOnly
            request = .question(question)

        case .planApproval(let plan):
            guard plan.responseCapability == .writeBack else {
                return false
            }
            // The sourceOnly invariant requires options to be empty; reconstruct triggers init to re-validate.
            request = .planApproval(
                PlanApprovalRequest(
                    id: plan.id,
                    requestedAt: plan.requestedAt,
                    anchor: plan.anchor,
                    responseCapability: .sourceOnly,
                    prompt: plan.prompt,
                    responseOptions: []
                )
            )

        case .userAction(var external):
            guard external.responseCapability == .dismissOnly else {
                return false
            }
            external.responseCapability = .sourceOnly
            request = .userAction(external)
        }

        return true
    }

    private static func mergeRequest(
        _ existing: UserInputRequest,
        _ incoming: UserInputRequest
    ) -> UserInputRequest {
        precondition(existing.id == incoming.id, "cannot merge different user input requests")

        switch (existing, incoming) {
        case (.approval(let old), .approval(let new)):
            precondition(old.resolutionAuthority == new.resolutionAuthority, "approval authority cannot change")
            precondition(
                old.toolActivityKey == new.toolActivityKey,
                "approval toolActivityKey cannot change for one UserInputID"
            )
            return .approval(
                ApprovalRequest(
                    id: old.id,
                    requestedAt: min(old.requestedAt, new.requestedAt),
                    toolActivityKey: old.toolActivityKey,
                    responseCapability: mergeCapability(
                        old.responseCapability,
                        new.responseCapability
                    ),
                    prompt: new.prompt,
                    resolutionAuthority: old.resolutionAuthority,
                    availablePersistence: old.availablePersistence.union(new.availablePersistence)
                )
            )

        case (.question(let old), .question(let new)):
            precondition(
                old.anchor == new.anchor,
                "question anchor cannot change for one UserInputID"
            )
            return .question(
                QuestionRequest(
                    id: old.id,
                    requestedAt: min(old.requestedAt, new.requestedAt),
                    anchor: old.anchor,
                    responseCapability: mergeCapability(
                        old.responseCapability,
                        new.responseCapability
                    ),
                    prompt: new.prompt
                )
            )

        case (.planApproval(let old), .planApproval(let new)):
            precondition(
                old.anchor == new.anchor,
                "planApproval anchor cannot change for one UserInputID"
            )
            let mergedCapability = mergeCapability(
                old.responseCapability,
                new.responseCapability
            )
            // options follow capability: writeBack takes the writeBack side's options,
            // sourceOnly must be empty (init invariant).
            let mergedOptions: [PlanApprovalResponseOption]
            switch (old.responseCapability, new.responseCapability) {
            case (.writeBack, _):
                mergedOptions = old.responseOptions
            case (_, .writeBack):
                mergedOptions = new.responseOptions
            default:
                mergedOptions = []
            }
            return .planApproval(
                PlanApprovalRequest(
                    id: old.id,
                    requestedAt: min(old.requestedAt, new.requestedAt),
                    anchor: old.anchor,
                    responseCapability: mergedCapability,
                    prompt: new.prompt,
                    responseOptions: mergedOptions
                )
            )

        case (.userAction(let old), .userAction(let new)):
            precondition(old.server == new.server, "userAction server cannot change for one UserInputID")
            return .userAction(
                UserActionRequest(
                    id: old.id,
                    requestedAt: min(old.requestedAt, new.requestedAt),
                    server: old.server,
                    responseCapability: mergeCapability(
                        old.responseCapability,
                        new.responseCapability
                    ),
                    prompt: new.prompt
                )
            )

        default:
            preconditionFailure("one UserInputID cannot change request kind")
        }
    }

    private static func mergeCapability(
        _ existing: UserInputResponseCapability,
        _ incoming: UserInputResponseCapability
    ) -> UserInputResponseCapability {
        // Partial order writeBack > dismissOnly > sourceOnly; merging takes the stronger.
        if existing == .writeBack || incoming == .writeBack {
            return .writeBack
        }
        if existing == .dismissOnly || incoming == .dismissOnly {
            return .dismissOnly
        }
        return .sourceOnly
    }

    private static func mergeResolution(
        _ existing: UserInputResolution?,
        _ incoming: UserInputResolution?
    ) -> UserInputResolution? {
        switch (existing, incoming) {
        case (nil, _):
            return incoming
        case (_, nil):
            return existing
        case (.resolvedAtSource, .approval), (.resolvedAtSource, .questionAnswered),
             (.resolvedAtSource, .userActionDismissed):
            return incoming
        case (.approval, .resolvedAtSource), (.questionAnswered, .resolvedAtSource),
             (.userActionDismissed, .resolvedAtSource):
            return existing
        case (.some, .some):
            return existing
        }
    }

    private static func validate(
        _ resolution: UserInputResolution?,
        for kind: UserInputKind
    ) {
        guard let resolution else { return }
        switch (kind, resolution) {
        case (.approval, .approval), (.question, .questionAnswered),
             (.userAction, .userActionDismissed),
             (_, .resolvedAtSource):
            return
        default:
            preconditionFailure("user input resolution does not match request kind")
        }
    }
}
