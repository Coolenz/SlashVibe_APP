import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public struct AgentMonitorDisplayProjection: Sendable {
    public static let maximumTaskCount = 20

    private let readyCompletionAfter: Date
    private let ordering: AgentSessionOrdering
    private let memory: SessionListOrderingMemory
    private let frozen: Bool

    /// - Parameters:
    ///   - memory: ordering memory (freshness, effective activity, device-read, debounce); defaults to empty, i.e. the initial order.
    ///   - frozen: the user is browsing on the device: sessions already in the list keep their last position, and only new sessions are inserted (safe refresh point).
    public init(readyCompletionAfter: Date = .distantPast, ordering: AgentSessionOrdering = .default,
                memory: SessionListOrderingMemory = SessionListOrderingMemory(startedAt: .distantFuture),
                frozen: Bool = false) {
        self.readyCompletionAfter = readyCompletionAfter
        self.ordering = ordering
        self.memory = memory
        self.frozen = frozen
    }

    // Replay can arrive after connection; completion event time defines history.
    private func screenStatus(for presence: AgentPresence) -> PresenceStatus {
        if presence.status == .completed,
           let endedAt = Self.completionDate(of: presence),
           endedAt <= readyCompletionAfter {
            return .ready // Domain ready maps to Screen IDLE, not Screen READY.
        }
        return presence.status
    }

    public func makeTaskBoard(
        from snapshot: AgentMonitorSnapshot,
        selectedCardID: String? = nil,
        previousOrder: [String] = [],
        questionProgressByCardID: [String: ScreenQuestionProgress] = [:],
        generatedAt: Date = Date()
    ) -> TaskBoardSnapshot {
        let presences = snapshot.presences.values
            .filter { $0.currentMainTurn != nil }
            // Device dashboard v1 does not show OpenCode sessions (design/agents/opencode.md "Presentation");
            // the entry excludes them explicitly, and an OpenCode that leaks into makeCard crashes in provider(for:) to expose it.
            .filter { $0.id.product != .openCode }
        // First order all sessions by the chosen policy, then take the first maximumTaskCount (cutting before ordering would cut off fresh-group members).
        let visible = Array(stableOrder(presences, previousOrder: previousOrder, now: generatedAt)
            .prefix(Self.maximumTaskCount))
        let stableSelection = selectedCardID.flatMap { selected in
            visible.contains(where: { Self.cardID(for: $0.id) == selected }) ? selected : nil
        } ?? visible.first.map { Self.cardID(for: $0.id) }

        let cards = visible.map { presence in
            let cardID = Self.cardID(for: presence.id)
            return makeCard(
                from: presence,
                isSelected: cardID == stableSelection,
                questionProgress: questionProgressByCardID[cardID],
                generatedAt: generatedAt
            )
        }
        return TaskBoardSnapshot(
            cards: cards,
            hiddenCount: max(0, presences.count - cards.count),
            selectedCardID: stableSelection,
            generatedAt: generatedAt
        )
    }

    private func makeCard(
        from presence: AgentPresence,
        isSelected: Bool,
        questionProgress: ScreenQuestionProgress?,
        generatedAt: Date
    ) -> TaskCardSnapshot {
        let turn = presence.currentMainTurn!
        let state = Self.boardState(for: screenStatus(for: presence))
        let prompt = turn.taskPrompt ?? ""
        // If there is a rewritten short text use it (original reply → short text); otherwise it is the original reply.
        let completion = Self.completionText(from: turn.state) ?? ""
        let progress = progressText(for: presence, completion: completion)
        let interaction = Self.interaction(for: presence, questionProgress: questionProgress)
        // The terminal-state duration is fixed at the round-end event accepted by the host app; a refreshed snapshot cannot keep accumulating.
        let elapsedThrough: Date
        switch turn.state {
        case .working:
            elapsedThrough = generatedAt
        case .completed(let completion), .failed(let completion), .aborted(let completion):
            elapsedThrough = completion.endedAt
        }
        return TaskCardSnapshot(
            id: Self.cardID(for: presence.id),
            provider: Self.provider(for: presence),
            title: Self.visibleText(presence.session.title)
                ?? Self.visibleText(turn.taskPrompt)
                ?? Self.fallbackTitle(for: presence.id.product),
            boardState: state,
            progressText: progress,
            promptText: prompt,
            replyText: completion,
            interaction: interaction,
            elapsedSeconds: max(0, Int(elapsedThrough.timeIntervalSince(turn.startedAt))),
            isSelected: isSelected
        )
    }

    private static func completionDate(of presence: AgentPresence) -> Date? {
        guard let turn = presence.currentMainTurn else { return nil }
        switch turn.state {
        case .completed(let completion), .failed(let completion), .aborted(let completion):
            return completion.endedAt
        case .working:
            return nil
        }
    }

    private func stableOrder(
        _ presences: some Collection<AgentPresence>,
        previousOrder: [String],
        now: Date
    ) -> [AgentPresence] {
        let rank = Dictionary(previousOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { first, _ in first })
        // Same time: keep the previous relative position; if still indistinguishable use the session ID, so the result is deterministic.
        func tieBreak(_ lhs: AgentPresence, _ rhs: AgentPresence) -> Bool {
            let left = rank[Self.cardID(for: lhs.id)] ?? Int.max, right = rank[Self.cardID(for: rhs.id)] ?? Int.max
            if left != right { return left < right }
            return Self.cardID(for: lhs.id) < Self.cardID(for: rhs.id)
        }
        let ordered: [AgentPresence]
        switch ordering {
        case .needsYouFirst:
            // Fixed tiers: ERROR → WAITING → READY → WORKING → IDLE → UNKNOWN; within a tier by effective activity time, newest first.
            ordered = presences.sorted { lhs, rhs in
                let left = attentionTier(of: lhs, now: now), right = attentionTier(of: rhs, now: now)
                if left != right { return left < right }
                let leftActivity = memory.effectiveActivity(of: lhs), rightActivity = memory.effectiveActivity(of: rhs)
                if leftActivity != rightActivity { return leftActivity > rightActivity }
                return tieBreak(lhs, rhs)
            }
        case .freshness:
            // L1 fresh group (by trigger time, newest first, fixed within the period) → regular group (by effective activity time, newest first).
            ordered = presences.sorted { lhs, rhs in
                let left = memory.freshTrigger(cardID: Self.cardID(for: lhs.id))
                let right = memory.freshTrigger(cardID: Self.cardID(for: rhs.id))
                switch (left, right) {
                case let (left?, right?) where left != right: return left > right
                case (_?, nil): return true
                case (nil, _?): return false
                case (_?, _?): return tieBreak(lhs, rhs)
                case (nil, nil):
                    let leftActivity = memory.effectiveActivity(of: lhs), rightActivity = memory.effectiveActivity(of: rhs)
                    if leftActivity != rightActivity { return leftActivity > rightActivity }
                    return tieBreak(lhs, rhs)
                }
            }
        case .newestResponse:
            // By most recent effective activity (a session may move forward at most once within 10 seconds).
            ordered = presences.sorted { lhs, rhs in
                let left = memory.recentKey(of: lhs), right = memory.recentKey(of: rhs)
                if left != right { return left > right }
                return tieBreak(lhs, rhs)
            }
        }
        return frozen ? Self.holdingPreviousPositions(ordered, previousOrder: previousOrder) : ordered
    }

    /// Tier: 0 ERROR, 1 WAITING, 2 READY (unseen on the device), 3 WORKING, 4 IDLE, 5 UNKNOWN (stopped, result unknown).
    private func attentionTier(of presence: AgentPresence, now: Date) -> Int {
        switch screenStatus(for: presence) {
        case .failed: return 0
        case .needsApproval, .needsAnswer: return 1
        case .completed:
            if let completedAt = Self.completionDate(of: presence),
               memory.isViewedOnDevice(presence, completedAt: completedAt, now: now) {
                return 4
            }
            return 2
        case .working: return 3
        case .ready: return 4
        case .aborted: return 5
        }
    }

    /// Safe refresh point: sessions already in the list last time stay in the last order, and new sessions are inserted at their position in the new order.
    private static func holdingPreviousPositions(_ ordered: [AgentPresence], previousOrder: [String]) -> [AgentPresence] {
        guard !previousOrder.isEmpty else { return ordered }
        let known = Set(previousOrder)
        var held = previousOrder.compactMap { id in ordered.first { cardID(for: $0.id) == id } }
        for (index, presence) in ordered.enumerated() where !known.contains(cardID(for: presence.id)) {
            held.insert(presence, at: min(index, held.count))
        }
        return held
    }

    static func cardID(for id: SessionID) -> String {
        "\(productKey(id.product)):\(id.productSessionID)"
    }

    public static func isSessionCard(_ card: TaskCardSnapshot, for product: AgentProduct) -> Bool {
        card.id.hasPrefix("\(productKey(product)):")
    }

    static func jumpAnchor(
        forTaskID taskID: UInt64,
        in snapshot: AgentMonitorSnapshot
    ) -> JumpAnchor? {
        let matches = snapshot.presences.values.filter {
            $0.currentMainTurn != nil
                && TaskCardInteractionIdentifiers.taskID(for: cardID(for: $0.id)) == taskID
        }
        guard matches.count == 1 else { return nil }
        return matches[0].jumpAnchor
    }

    private static let screenBackOptionKey = "screen-question-back"

    private static func productKey(_ product: AgentProduct) -> String {
        switch product {
        case .claudeCode: "claude"
        case .codex: "codex"
        case .openCode: "opencode"
        case .grokBot: "grok"
        }
    }

    private static func provider(for presence: AgentPresence) -> ScreenTaskProvider {
        switch presence.id.product {
        case .claudeCode: .claudeCode
        case .codex:
            switch presence.surface {
            case .cli: .codexCLI
            case .gui: .codexApp
            case .unknown: .unknown
            }
        case .openCode:
            // The dashboard entry has excluded OpenCode; reaching here = the exclusion filter was bypassed, and the crash exposes the broken contract.
            preconditionFailure("OpenCode sessions are excluded from the board projection")
        case .grokBot: .grokBot
        }
    }

    private static func fallbackTitle(for product: AgentProduct) -> String {
        switch product {
        case .claudeCode: "Claude task"
        case .codex: "Codex task"
        case .openCode: "OpenCode task"
        case .grokBot: "Grok task"
        }
    }

    private static func boardState(for status: PresenceStatus) -> BoardState {
        switch status {
        case .needsApproval: .approve
        case .needsAnswer: .input
        case .working: .run
        case .completed: .check
        case .failed: .error
        case .aborted, .ready: .idle
        }
    }

    private func progressText(for presence: AgentPresence, completion: String) -> String {
        if !presence.inputInbox.pendingPlanApprovals.isEmpty {
            return "Plan complete · approve on Mac"
        }
        if let approval = presence.inputInbox.pendingApprovals.first {
            return approval.prompt.reason ?? "Approval required"
        }
        if let question = presence.inputInbox.nextQuestion {
            return Self.firstUnansweredQuestion(in: question, inbox: presence.inputInbox)?.text ?? "Input required"
        }
        if let progress = presence.currentMainTurn?.progress?.text { return progress }
        if !completion.isEmpty { return completion }
        switch screenStatus(for: presence) {
        case .working: return "Working"
        case .completed: return "Ready"
        case .failed: return "Failed"
        case .aborted: return "Stopped"
        case .ready: return "Idle"
        case .needsApproval: return "Approval required"
        case .needsAnswer: return "Input required"
        }
    }

    private static func completionText(from state: TurnState) -> String? {
        switch state {
        case .completed(let completion), .failed(let completion), .aborted(let completion):
            completion.text
        case .working:
            nil
        }
    }

    private static func interaction(
        for presence: AgentPresence,
        questionProgress: ScreenQuestionProgress?
    ) -> TaskCardInteractionSnapshot? {
        let cardID = cardID(for: presence.id)
        if let plan = presence.inputInbox.pendingPlanApprovals.first {
            return hostInteraction(
                cardID: cardID,
                requestID: plan.id.requestKey,
                question: "Plan complete. Review and approve on Mac."
            )
        }
        if let approval = presence.inputInbox.pendingApprovals.first {
            return hostInteraction(
                cardID: cardID,
                requestID: approval.id.requestKey,
                question: approval.prompt.reason ?? "Review this approval on Mac."
            )
        }
        if let request = presence.inputInbox.nextQuestion,
           let question = firstUnansweredQuestion(in: request, inbox: presence.inputInbox) {
        // A synchronous question group is projected as answerable only if the whole group can be answered on the Screen; if any one cannot, the whole group is opened on the Mac.
            let progress = questionProgress?.request == request ? questionProgress : nil
            if screenChoiceQuestions(in: request, inbox: presence.inputInbox) != nil,
               let current = answerableQuestion(
                   in: request, inbox: presence.inputInbox,
                   cursor: progress?.cursor ?? 0, cardID: cardID) {
                return waitingInteraction(
                    for: request, cardID: cardID, current: current, draft: progress?.draftShown)
            }
            return hostInteraction(
                cardID: cardID,
                requestID: request.id.requestKey,
                question: question.text,
                questionType: questionType(of: question)
            )
        }
        if presence.jumpAnchor != nil {
            return hostInteraction(
                cardID: cardID,
                requestID: presence.id.productSessionID,
                question: "Open this session on Mac."
            )
        }
        return nil
    }

    private static func questionType(of question: QuestionItem) -> TaskCardQuestionType {
        if case .freeText = question.answerMode { return .freeText }
        return .openOnMac
    }

    /// A question that can be answered on the Screen: a synchronous question is taken by cursor, and for an asynchronous question the next unanswered one is taken.
    struct ScreenAnswerableQuestion {
        let index: Int
        let question: QuestionItem
        let options: [QuestionOption]
        let waitingID: UInt64
    }

    static func answerableQuestion(
        in request: QuestionRequest,
        inbox: UserInputInbox,
        cursor: Int,
        cardID: String
    ) -> ScreenAnswerableQuestion? {
        guard request.responseCapability == .writeBack else { return nil }
        let index: Int
        if request.anchor.isBlocking {
            index = cursor
        } else {
            guard let question = firstUnansweredQuestion(in: request, inbox: inbox),
                  let position = request.prompt.questions.firstIndex(where: { $0.id == question.id })
            else { return nil }
            index = position
        }
        guard request.prompt.questions.indices.contains(index) else { return nil }
        let question = request.prompt.questions[index]
        guard let options = answerOptions(for: question) else { return nil }
        return ScreenAnswerableQuestion(
            index: index,
            question: question,
            options: options,
            waitingID: TaskCardInteractionIdentifiers.waitingID(
                taskID: cardID,
                requestID: request.id.requestKey,
                question: question.id.questionKey
            )
        )
    }

    /// Answer options for a question on the Screen: single or multiple choice, 1 to 6 items (Other takes one); other question types cannot be answered.
    /// The upper limit matches the option count of field 8.
    private static func answerOptions(for question: QuestionItem) -> [QuestionOption]? {
        switch question.answerMode {
        case .freeText:
            return nil
        case .singleChoice(let options), .multipleChoice(let options):
            guard (1...6).contains(options.count) else { return nil }
            return options
        }
    }

    private static func screenChoiceQuestions(
        in request: QuestionRequest,
        inbox: UserInputInbox
    ) -> [(QuestionItem, [QuestionOption])]? {
        guard request.responseCapability == .writeBack else { return nil }
        // An asynchronous question shows only the next unanswered question and is submitted question by question; a synchronous question is answered and submitted as a whole group.
        let questions: [QuestionItem]
        if request.anchor.isBlocking {
            questions = request.prompt.questions
        } else {
            guard let question = firstUnansweredQuestion(in: request, inbox: inbox) else { return nil }
            questions = [question]
        }
        var result: [(QuestionItem, [QuestionOption])] = []
        result.reserveCapacity(questions.count)
        for question in questions {
            // If any question in the group cannot be answered on the Screen, the whole group goes through "Open on Mac": a synchronous group is submitted all at once, and partial answers have no exit.
            guard let options = answerOptions(for: question) else { return nil }
            result.append((question, options))
        }
        return result.isEmpty ? nil : result
    }

    private static func firstUnansweredQuestion(
        in request: QuestionRequest,
        inbox: UserInputInbox
    ) -> QuestionItem? {
        let answers = inbox.questionAnswers[request.id] ?? [:]
        return request.prompt.questions.first { answers[$0.id] == nil }
    }

    private static func hostInteraction(
        cardID: String,
        requestID: String,
        question: String,
        questionType: TaskCardQuestionType = .openOnMac,
        options: [(key: String, label: String)] = [("open-on-mac", "Open on Mac")]
    ) -> TaskCardInteractionSnapshot {
        let waitingID = TaskCardInteractionIdentifiers.waitingID(
            taskID: cardID,
            requestID: requestID,
            question: question
        )
        let projectedOptions = options.map { option in
            TaskCardInteractionOptionSnapshot(
                id: TaskCardInteractionIdentifiers.optionID(
                    waitingID: waitingID,
                    optionKey: option.key
                ),
                label: option.label,
                kind: .normal
            )
        }
        return TaskCardInteractionSnapshot(
            kind: .hostHandoff,
            waitingID: waitingID,
            question: question,
            options: projectedOptions,
            waiting: TaskCardWaitingPresentation(questionType: questionType, rightAction: .openOnMac)
        )
    }

    private static func waitingInteraction(
        for request: QuestionRequest,
        cardID: String,
        current: ScreenAnswerableQuestion,
        draft: TaskCardWaitingDraft?
    ) -> TaskCardInteractionSnapshot {
        var projectedOptions = current.options.map { option in
            TaskCardInteractionOptionSnapshot(
                id: TaskCardInteractionIdentifiers.optionID(
                    waitingID: current.waitingID,
                    optionKey: option.id.optionKey
                ),
                label: option.label,
                kind: option.allowsFreeform ? .other : .normal
            )
        }
        // This kind of navigation item (back) is rendered only for the simulated screen; the wire encoding numbers by answer position and does not accept it.
        let includesBack = request.anchor.isBlocking && current.index > 0
        if includesBack {
            projectedOptions.append(TaskCardInteractionOptionSnapshot(
                id: TaskCardInteractionIdentifiers.navigationOptionID(
                    waitingID: current.waitingID,
                    action: screenBackOptionKey
                ),
                label: "Back",
                kind: .navigationBack
            ))
        }
        let questionType: TaskCardQuestionType =
            if case .multipleChoice = current.question.answerMode { .multipleChoice } else { .singleChoice }
        let rightAction: TaskCardRightAction
        if !request.anchor.isBlocking {
            rightAction = .submitQuestion
        } else if current.index == request.prompt.questions.count - 1 {
            rightAction = .submitGroup
        } else {
            rightAction = .nextQuestion
        }
        return TaskCardInteractionSnapshot(
            kind: .waiting,
            waitingID: current.waitingID,
            question: current.question.text,
            options: projectedOptions,
            waiting: TaskCardWaitingPresentation(
                questionType: questionType,
                rightAction: rightAction,
                allowsPreviousQuestion: includesBack,
                draft: draft
            )
        )
    }

    private static func visibleText(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}
