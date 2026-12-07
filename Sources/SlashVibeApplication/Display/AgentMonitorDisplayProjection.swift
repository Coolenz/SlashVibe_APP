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
        // Which agents the dashboard shows is an explicit mapping per agent (showsOnBoard); an agent that leaks past it anyway
        // crashes in providerCode(for:), which exposes the broken contract.
        let presences = snapshot.presences.values
            .filter { $0.currentMainTurn != nil && Self.showsOnBoard($0.id.product) }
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
            providerCode: Self.providerCode(for: presence),
            title: Self.visibleText(presence.session.title)
                ?? Self.visibleText(turn.taskPrompt)
                ?? Self.fallbackTitle(for: presence.id.product),
            boardState: state,
            progressText: progress,
            promptText: prompt,
            replyText: completion,
            interaction: interaction,
            elapsedSeconds: max(0, Int(elapsedThrough.timeIntervalSince(turn.startedAt))),
            isSelected: isSelected,
            agentProduct: presence.id.product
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

    private static func visibleText(_ value: String?) -> String? {
        let text = value?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
        return text.isEmpty ? nil : text
    }
}
