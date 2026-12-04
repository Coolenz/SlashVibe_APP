import Combine
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure

/// MainActor projection: `AgentMonitorCoordinator.snapshots` → a single `uiState` commit.
/// Hover / expand are local interaction state.
///
/// Unified list model: all sessions sorted descending by the time of the user's most recent prompt
/// (main turn `startedAt`), with no cap, no dwell filter, no rank ordering.
/// Panel open/close is purely manual (click the orb to open, click the top bar to collapse).
/// List = the full snapshot of the reachable domain — the coordinator only publishes active presences,
/// a session disappears from the list once it leaves the reachable domain, with no historical cache projection.
@MainActor
final class AgentIslandModel: ObservableObject {
    @Published private(set) var presentationState: AgentIslandPresentationState = .empty
    /// Visual-only; does not change panel height.
    @Published private(set) var highlightedCardID: IslandCardID?
    /// True while a drag owns the panel: surface changes wait for the drag to end
    /// (`AgentIslandView.synchronizeMotion`), and the panel frame is not re-derived.
    @Published private(set) var isDragging = false
    /// True while the user drags the expanded-surface resize grip.
    @Published private(set) var isResizing = false
    /// User-chosen expanded (peek) surface size; nil falls back to the default.
    @Published private(set) var customPeekSize: CGSize?
    /// Show the task checklist on session cards.
    @Published private(set) var showTasks: Bool

    var uiState: AgentIslandUIState { presentationState.uiState }
    var expandedCardID: IslandCardID? { presentationState.expandedCardID }
    var isPeekOpen: Bool { presentationState.isPeekOpen }

    private let coordinator: AgentMonitorCoordinator
    /// Source of truth for account quota (Claude Code statusLine / Codex app-server); nil = no quota pipeline
    /// (test assembly), the card header line never appears.
    private let quota: AgentQuotaCoordinator?
    /// Unread debug synthesis (device stand-in: completion establishes × read clears × leaving the snapshot revokes ×
    /// jump clears immediately); nil = no unread pipeline (test assembly), cards never show an unread dot.
    private let unread: IslandUnreadTracker?
    private let defaults: UserDefaults
    /// Triggers one immediate liveness probe when the Island opens (manually or auto-popped by a new event), so that
    /// zombie turns are declared dead without waiting for the next 3s tick (working→idle refreshes at the moment the user looks at the list).
    private let onPeekOpen: (@MainActor @Sendable () async -> Void)?
    private var snapshotTask: Task<Void, Never>?
    private var quotaTask: Task<Void, Never>?
    private var unreadTask: Task<Void, Never>?
    private var lastSnapshot = AgentMonitorSnapshot(presences: [:])
    private var lastQuotaMap = AgentQuotaSnapshotMap.empty
    private var lastUnreadSessions: Set<SessionID> = []
    private var actionError: String?
    /// Attention event IDs (approvals + questions) already shown to the user.
    /// Used to detect NEW events for auto-open — avoids re-popping after user closes.
    private var seenAttentionEventIDs: Set<UserInputID> = []
    /// Sessions that were already in a terminal state (completed/failed) last snapshot.
    /// Used to detect NEW terminal transitions for auto-open.
    private var seenTerminalSessions: Set<SessionID> = []

    private enum Preferences {
        static let peekSizeWidthKey = AppPreferenceKeys.AgentIsland.peekSizeWidth
        static let peekSizeHeightKey = AppPreferenceKeys.AgentIsland.peekSizeHeight
        static let showTasksKey = AppPreferenceKeys.AgentIsland.showTasks
    }

    init(
        coordinator: AgentMonitorCoordinator,
        defaults: UserDefaults,
        quota: AgentQuotaCoordinator? = nil,
        unread: IslandUnreadTracker? = nil,
        onPeekOpen: (@MainActor @Sendable () async -> Void)? = nil
    ) {
        self.coordinator = coordinator
        self.quota = quota
        self.unread = unread
        self.defaults = defaults
        self.onPeekOpen = onPeekOpen
        self.showTasks = defaults.object(forKey: Preferences.showTasksKey) as? Bool ?? true
        if defaults.object(forKey: Preferences.peekSizeWidthKey) != nil {
            let width = defaults.double(forKey: Preferences.peekSizeWidthKey)
            let height = defaults.double(forKey: Preferences.peekSizeHeightKey)
            if width > 0, height > 0 {
                customPeekSize = CGSize(width: width, height: height)
            }
        }
    }

    func activate() {
        guard snapshotTask == nil else { return }

        snapshotTask = Task { [weak self] in
            guard let self else { return }
            let stream = await coordinator.makeSnapshotStream()
            for await snapshot in stream {
                guard !Task.isCancelled else { return }
                self.lastSnapshot = snapshot
                self.commitProjection()
            }
        }
        if let quota {
            quotaTask = Task { [weak self, quota] in
                let stream = await quota.makeSnapshotStream()
                for await map in stream {
                    guard let self, !Task.isCancelled else { return }
                    self.lastQuotaMap = map
                    self.commitProjection()
                }
            }
        }
        if let unread {
            unreadTask = Task { [weak self, unread] in
                let stream = await unread.makeUnreadStream()
                for await sessions in stream {
                    guard let self, !Task.isCancelled else { return }
                    self.lastUnreadSessions = sessions
                    self.commitProjection()
                }
            }
        }
    }

    /// Gate disabled (signed out / onboarding not finished): stop consuming snapshots and clear the projection, returning to the empty state.
    func deactivate() {
        snapshotTask?.cancel()
        snapshotTask = nil
        quotaTask?.cancel()
        quotaTask = nil
        unreadTask?.cancel()
        unreadTask = nil
        lastSnapshot = AgentMonitorSnapshot(presences: [:])
        lastQuotaMap = AgentQuotaSnapshotMap.empty
        lastUnreadSessions = []
        commitProjection()
    }

    func setHighlightedCard(_ id: IslandCardID?) {
        guard highlightedCardID != id else { return }
        highlightedCardID = id
    }

    func toggleExpandedCard(_ id: IslandCardID) {
        var next = presentationState
        if next.expandedCardID == id {
            next.expandedCardID = nil
        } else {
            next.expandedCardID = id
        }
        presentationState = next
    }

    func setDragging(_ dragging: Bool) {
        guard isDragging != dragging else { return }
        isDragging = dragging
    }

    func setResizing(_ resizing: Bool) {
        guard isResizing != resizing else { return }
        isResizing = resizing
        // Collapse the expanded card immediately when a resize starts: long replies no longer take part in ad-hoc reflow.
        if resizing, presentationState.expandedCardID != nil {
            var next = presentationState
            next.expandedCardID = nil
            presentationState = next
        }
    }

    /// Update the user-chosen expanded (peek) surface size in memory.
    /// Called once per event during a resize drag (content reflows instantly to the new size);
    /// on release, `commitCustomPeekSize` persists it once.
    func setCustomPeekSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        let rounded = CGSize(width: ceil(size.width), height: ceil(size.height))
        guard customPeekSize != rounded else { return }
        customPeekSize = rounded
    }

    /// Persist the final expanded (peek) surface size (called when the resize is released,
    /// not written to UserDefaults on every drag event).
    func commitCustomPeekSize() {
        guard let size = customPeekSize else { return }
        defaults.set(size.width, forKey: Preferences.peekSizeWidthKey)
        defaults.set(size.height, forKey: Preferences.peekSizeHeightKey)
    }

    func togglePeek() {
        var next = presentationState
        if next.isPeekOpen {
            next.expandedCardID = nil
            next.isPeekOpen = false
        } else {
            next.isPeekOpen = true
            pingLiveness()
        }
        presentationState = next
    }

    func closePeek() {
        guard isPeekOpen else { return }
        var next = presentationState
        next.expandedCardID = nil
        next.isPeekOpen = false
        presentationState = next
    }

    func approve(_ request: ApprovalRequest) {
        SlashVibeLog.log(
            "island.approve request=\(String(request.id.requestKey.prefix(20)))",
            category: .agent,
            level: .debug
        )
        Task { await submitApproval(request, decision: .approve) }
    }

    func deny(_ request: ApprovalRequest) {
        SlashVibeLog.log(
            "island.deny request=\(String(request.id.requestKey.prefix(20)))",
            category: .agent,
            level: .debug
        )
        Task { await submitApproval(request, decision: .deny) }
    }

    func approveAll(sessionID: SessionID) {
        Task {
            let requests = lastSnapshot.presences[sessionID]?
                .inputInbox.pendingApprovals
                .filter { $0.responseCapability == .writeBack }
                ?? []
            for request in requests {
                do {
                    let submission = try ApprovalSubmission(request: request, decision: .approve)
                    try await coordinator.submit(submission)
                } catch {
                    actionError = Self.writebackErrorDescription(error)
                    commitProjection()
                    return
                }
            }
            actionError = nil
            commitProjection()
        }
    }

    /// Async questions skipped locally (collapse the card; the question stays pending, and the card is closed as a fallback at the turn's terminal state).
    /// Produces no answer and no resolution; v1 provides no re-entry.
    private var skippedQuestionIDs: Set<UserInputID> = []

    /// Resolved/vanished requests no longer occupy skip state, preventing accumulation in long runs.
    private func pruneSkippedQuestions() {
        guard !skippedQuestionIDs.isEmpty else { return }
        var pendingIDs = Set<UserInputID>()
        for (_, presence) in lastSnapshot.presences {
            for (_, turn) in presence.turns {
                for activity in turn.activityLog.activities {
                    guard case .userInput(let input) = activity, input.isPending else { continue }
                    pendingIDs.insert(input.id)
                }
            }
        }
        skippedQuestionIDs.formIntersection(pendingIDs)
    }

    func skipQuestion(request: QuestionRequest) {
        skippedQuestionIDs.insert(request.id)
        commitProjection()
    }

    func submitQuestion(request: QuestionRequest, answers: [QuestionAnswer]) {
        let isCodex = request.id.sessionID.product == .codex
        Task {
            do {
                let submission = try QuestionSubmission(request: request, answers: answers)
                try await coordinator.submit(submission)
                actionError = nil
            } catch {
                // Codex question (IPC lane) failures are silent to the user by convention: the question stays
                // pending (capability was already degraded to sourceOnly when routeUnavailable),
                // only logged for troubleshooting (silence is the established failure policy; see the header note of `CodexIPCRouteIngress`).
                if isCodex {
                    SlashVibeLog.log(
                        "island.questionSubmit failed silently product=codex request=\(String(request.id.requestKey.prefix(20))) error=\(error)",
                        category: .agent,
                        level: .warning
                    )
                    return
                }
                actionError = Self.writebackErrorDescription(error)
                commitProjection()
            }
        }
    }

    func submitPlanApproval(request: PlanApprovalRequest, responseOptionKey: String, feedback: String?) {
        SlashVibeLog.log(
            "island.planApproval response=\(responseOptionKey) feedback=\(feedback != nil) request=\(String(request.id.requestKey.prefix(20)))",
            category: .agent,
            level: .debug
        )
        Task {
            do {
                let submission = try PlanApprovalSubmission(
                    request: request,
                    responseOptionKey: responseOptionKey,
                    feedback: feedback
                )
                try await coordinator.submit(submission)
                actionError = nil
            } catch {
                SlashVibeLog.log(
                    "island.planApproval failed response=\(responseOptionKey) error=\(error)",
                    category: .agent,
                    level: .warning
                )
                actionError = Self.writebackErrorDescription(error)
                commitProjection()
            }
        }
    }

    func openJump(_ anchor: JumpAnchor?, sessionID: SessionID) {
        guard let anchor else { return }
        Task {
            do {
                try await coordinator.openJumpAnchor(anchor)
                // A successful jump marks local read (simulates the device's jump self-read); the jump-triggered
                // GUI navigation echo follows late, and the double clear is idempotent.
                unread?.markViewed(sessionID)
                actionError = nil
                commitProjection()
            } catch JumpAnchorExecutionError.targetNotFound {
                // The target terminal tab/session is gone. Record it for diagnosis, but do not surface a
                // notice yet: the user sees the same terminal activation without a session, as before.
                SlashVibeLog.log(
                    "island.jump targetNotFound session=\(sessionID.product)/\(String(sessionID.productSessionID.prefix(12)))",
                    category: .agent,
                    level: .warning
                )
                actionError = nil
                commitProjection()
            } catch {
                actionError = Self.jumpErrorDescription(error)
                commitProjection()
            }
        }
    }

    /// Wording for write-back failures of approve, answer, plan and ignore; the raw error only goes to the log.
    private static func writebackErrorDescription(_ error: Error) -> String {
        switch error {
        case UserInputWritebackError.routeUnavailable:
            return L10n.Notices.Island.routeUnavailable
        default:
            return L10n.Notices.Island.sendFailed
        }
    }

    private static func jumpErrorDescription(_ error: Error) -> String {
        switch error {
        case JumpAnchorExecutionError.hostUnavailable:
            return AppCopy.islandJumpUnavailable
        case JumpAnchorExecutionError.targetNotFound:
            return AppCopy.islandSessionGone
        case JumpAnchorExecutionError.executionFailed:
            return AppCopy.islandJumpFailed
        default:
            return AppCopy.islandJumpFailed
        }
    }

    // MARK: - Projection

    private func pingLiveness() {
        guard let onPeekOpen else { return }
        Task { await onPeekOpen() }
    }

    private func commitProjection() {
        pruneSkippedQuestions()
        let uiState = project(lastSnapshot)
        reconcileHighlightedCard(with: uiState.cards)

        // Detect new attention events for auto-open.
        let currentAttentionIDs = collectAttentionEventIDs(in: lastSnapshot)
        let currentTerminalSessions = collectTerminalSessions(in: lastSnapshot)
        let newAttentionIDs = currentAttentionIDs.subtracting(seenAttentionEventIDs)
        let newTerminalSessions = currentTerminalSessions.subtracting(seenTerminalSessions)
        let hasNewEvents = !newAttentionIDs.isEmpty || !newTerminalSessions.isEmpty
        seenAttentionEventIDs = currentAttentionIDs
        seenTerminalSessions = currentTerminalSessions

        var next = presentationState
        next.uiState = uiState
        next.expandedCardID = reconciledExpandedCardID(
            presentationState.expandedCardID,
            with: uiState.cards
        )
        // Auto-open + auto-expand on new blocking or terminal events.
        // Still expand when Peek is already open: otherwise the user's first tap only expands the collapsed card and the second tap hits Approve.
        if hasNewEvents {
            if !next.isPeekOpen {
                next.isPeekOpen = true
                pingLiveness()
            }
            if let target = firstCardID(
                for: newAttentionIDs,
                newTerminalSessions,
                in: uiState.cards
            ) {
                next.expandedCardID = target
            }
        }
        guard next != presentationState else { return }
        presentationState = next
    }

    /// Find the first card (in list order) matching a new attention event or terminal session.
    /// Priority: attention cards (approval/answer) before terminal cards (session).
    /// Card identity is unified as session; attention matching is decided by body content.
    private func firstCardID(
        for newAttentionIDs: Set<UserInputID>,
        _ newTerminalSessions: Set<SessionID>,
        in cards: [IslandCard]
    ) -> IslandCardID? {
        // First pass: attention cards.
        if let card = cards.first(where: { card in
            switch card.body {
            case .approval(let body):
                return body.items.contains { newAttentionIDs.contains($0.request.id) }
            case .planApproval(let body):
                return body.items.contains { newAttentionIDs.contains($0.request.id) }
            case .answer(let body):
                return newAttentionIDs.contains(body.request.id)
            case .userAction(let body):
                return body.items.contains { newAttentionIDs.contains($0.request.id) }
            default:
                return false
            }
        }) {
            return card.id
        }
        // Second pass: terminal cards.
        if let card = cards.first(where: { card in
            switch card.status {
            case .completed, .failed:
                return newTerminalSessions.contains(card.sessionID)
            default:
                return false
            }
        }) {
            return card.id
        }
        return nil
    }

    /// Approval / question / plan approval / userAction IDs currently pending across all sessions.
    private func collectAttentionEventIDs(in snapshot: AgentMonitorSnapshot) -> Set<UserInputID> {
        var ids = Set<UserInputID>()
        for presence in snapshot.presences.values {
            for approval in presence.inputInbox.pendingApprovals {
                ids.insert(approval.id)
            }
            for plan in presence.inputInbox.pendingPlanApprovals {
                ids.insert(plan.id)
            }
            for action in presence.inputInbox.pendingUserActions {
                ids.insert(action.id)
            }
            if let question = presence.inputInbox.nextQuestion {
                ids.insert(question.id)
            }
        }
        return ids
    }

    /// Session IDs currently in a terminal state (completed / failed).
    /// aborted is not in this set: an interruption is presented as IDLE and does not trigger the panel to auto-pop/expand.
    private func collectTerminalSessions(in snapshot: AgentMonitorSnapshot) -> Set<SessionID> {
        Set(snapshot.presences.values.compactMap { presence -> SessionID? in
            switch presence.status {
            case .completed, .failed: return presence.id
            default: return nil
            }
        })
    }

    private func reconcileHighlightedCard(with cards: [IslandCard]) {
        let cardIDs = Set(cards.map(\.id))
        if let highlightedCardID, !cardIDs.contains(highlightedCardID) {
            self.highlightedCardID = nil
        }
    }

    private func reconciledExpandedCardID(
        _ expandedCardID: IslandCardID?,
        with cards: [IslandCard]
    ) -> IslandCardID? {
        guard let expandedCardID else { return nil }
        let cardIDs = Set(cards.map(\.id))
        if cardIDs.contains(expandedCardID) {
            return expandedCardID
        }
        return nil
    }

    /// Unified list projection: one card per presence (list = full snapshot of the reachable domain).
    /// Sorting: descending by **the user's most recent prompt send time** (main turn `startedAt`), regardless of status —
    /// the agent's own activity output (tool calls / progress) does not raise the order; only a new prompt from the user
    /// brings a session to the front. Sessions with no main turn fall back to `lastActivityAt` (nil when there is no turn
    /// → sink to the bottom); equal prompt times are broken by `lastActivityAt` to prevent list jitter.
    ///
    /// On equal keys, the session id is the **deterministic final tie-breaker** — the sort input is the
    /// `.values` of the registry dictionary, whose iteration order changes with upserts; two cards with equal keys (such as multiple empty cards not
    /// replayed after app launch, whose activity times are all nil) would swap positions on every
    /// snapshot if input order were kept (observed: two Claude session cards swapping places every 3s).
    ///
    /// Scan domain = the tool-reachable domain. A session vanishes from the snapshot once it leaves the reachable domain
    /// (the coordinator only publishes active presences); the UI no longer needs an interrupted projection.
    private func project(_ snapshot: AgentMonitorSnapshot) -> AgentIslandUIState {
        let cards = snapshot.presences.values
            .sorted { lhs, rhs in
                let lt = Self.userPromptRecency(lhs)
                let rt = Self.userPromptRecency(rhs)
                if lt != rt { return lt > rt }
                if lhs.lastActivityAt != rhs.lastActivityAt {
                    return (lhs.lastActivityAt ?? .distantPast) > (rhs.lastActivityAt ?? .distantPast)
                }
                return lhs.id.productSessionID < rhs.id.productSessionID
            }
            .map { presence -> IslandCard in
                // quota / approvalMode / unread are injected uniformly after the card is built: the 7 body build paths
                // do not thread them through one by one, and session-level data is independent of the presence shape (working/approval/terminal).
                var card = makeCard(for: presence)
                card.accountQuota = accountQuota(for: presence.id.product)
                card.approvalMode = presence.approvalMode
                card.hasUnread = lastUnreadSessions.contains(presence.id)
                return card
            }

        return AgentIslandUIState(
            cards: cards,
            actionError: actionError
        )
    }

    /// provider → account quota projection. A snapshot with no main window (signed out / unavailable) = nil, and the card header line does not appear
    /// (silent contract, unlike the hardware widget's unavailable placeholder: the desktop has no prior slot, so no placeholder is shown).
    private func accountQuota(for product: AgentProduct) -> IslandAccountQuota? {
        // OpenCode has no local quota source, so the card header line never appears.
        let agentID: String
        switch product {
        case .claudeCode: agentID = AgentQuotaCoordinator.claudeCodeAgentID
        case .codex: agentID = AgentQuotaCoordinator.codexAgentID
        case .openCode: return nil
        case .grokBot: return nil
        }
        guard let snapshot = lastQuotaMap[agentID], let primary = snapshot.primary else {
            return nil
        }
        return IslandAccountQuota(
            primaryRemainingPercent: Self.remainingPercent(primary.usedPercent),
            primaryWindowMinutes: primary.windowMinutes,
            secondaryRemainingPercent: snapshot.secondary.map { Self.remainingPercent($0.usedPercent) },
            secondaryWindowMinutes: snapshot.secondary?.windowMinutes,
            primaryResetsAt: primary.resetsAt
        )
    }

    /// usedPercent (0…100) → remaining-balance percentage; the projection boundary does the 100−used conversion only once,
    /// on the same basis as the hardware token widget projection.
    private static func remainingPercent(_ usedPercent: Double) -> Double {
        100 - min(100, max(0, usedPercent.isFinite ? usedPercent : 0))
    }

    /// Sort key: time of the user's most recent prompt. Main turn `startedAt` = the moment that prompt was submitted
    /// (occurredAt of Codex UserPromptSubmit / Claude turn start observation).
    private static func userPromptRecency(_ presence: AgentPresence) -> Date {
        presence.currentMainTurn?.startedAt ?? presence.lastActivityAt ?? .distantPast
    }

    private func writeBackApprovals(in presence: AgentPresence) -> [ApprovalRequest] {
        presence.inputInbox.pendingApprovals
            .filter { $0.responseCapability == .writeBack }
    }

    private func submitApproval(
        _ request: ApprovalRequest,
        decision: ApprovalDecision,
        persistence: ApprovalPersistence? = nil
    ) async {
        do {
            let submission = try ApprovalSubmission(
                request: request, decision: decision, persistence: persistence
            )
            try await coordinator.submit(submission)
            actionError = nil
        } catch {
            SlashVibeLog.log(
                "island.submitApproval failed decision=\(decision) request=\(String(request.id.requestKey.prefix(20))) error=\(error)",
                category: .agent,
                level: .warning
            )
            actionError = Self.writebackErrorDescription(error)
            commitProjection()
        }
    }

    /// Secondary "Allow for this conversation" tier (session): the button is visible only when an MCP approval declares this tier.
    func approveForSession(_ request: ApprovalRequest) {
        SlashVibeLog.log(
            "island.approveForSession request=\(String(request.id.requestKey.prefix(20)))",
            category: .agent,
            level: .debug
        )
        Task { await submitApproval(request, decision: .approve, persistence: .session) }
    }

    /// userAction cancel: the action is derived by Domain from the destination (form→decline, verification→cancel).
    func submitUserActionDismissal(_ request: UserActionRequest) {
        SlashVibeLog.log(
            "island.dismissUserAction request=\(String(request.id.requestKey.prefix(20)))",
            category: .agent,
            level: .debug
        )
        Task {
            do {
                try await coordinator.submitUserActionDismissal(request)
                actionError = nil
            } catch {
                actionError = Self.writebackErrorDescription(error)
                commitProjection()
            }
        }
    }

    // MARK: - Card builder

    /// Session projection: **only one card per session**.
    /// When there is a pending approval, this card carries all parallel approvals (each approval has its own PERMISSION +
    /// Approve/Deny, with a session-level Approve All bar inside the card); with no approval it falls back by status to
    /// working / terminal / ready. Card identity is unified as `.session`, so state switches do not rebuild the view.
    private func makeCard(for presence: AgentPresence) -> IslandCard {
        let planApprovals = presence.inputInbox.pendingPlanApprovals
        let approvals = presence.inputInbox.pendingApprovals
        let userActions = presence.inputInbox.pendingUserActions
        let todoList = presenceTodoList(presence)
        // Priority: plan approval → tool approval → userAction → question
        // (plan approval does not enter Approve All; userAction does not carry the main action).
        if !planApprovals.isEmpty {
            return makePlanApprovalCard(presence: presence, todoList: todoList)
        }
        if !approvals.isEmpty {
            return makeApprovalCard(presence: presence, todoList: todoList)
        }
        if !userActions.isEmpty {
            return makeUserActionCard(presence: presence, todoList: todoList)
        }
        switch presence.status {
        case .needsAnswer:
            if let pending = presence.inputInbox.pendingQuestionStates
                .first(where: { !skippedQuestionIDs.contains($0.request.id) }) {
                return makeAnswerCard(
                    presence: presence,
                    question: pending.request,
                    answeredQuestions: pending.answeredQuestions,
                    todoList: todoList
                )
            }
            return makeWorkingCard(presence: presence, todoList: todoList)
        case .failed:
            return makeTerminalCard(presence: presence, failed: true, todoList: todoList)
        case .completed:
            return makeTerminalCard(presence: presence, failed: false, todoList: todoList)
        case .aborted:
            // UI presents as IDLE: an interrupted session is shown in the ready form (no interruption text, no glow,
            // tier 3), but status keeps .aborted so the badge shows "Idle".
            return makeAbortedCard(presence: presence, todoList: todoList)
        case .working, .needsApproval:
            return makeWorkingCard(presence: presence, todoList: todoList)
        case .ready:
            return makeReadyCard(presence: presence, todoList: todoList)
        }
    }

    /// Task list projection; returns nil when showTasks is off or the current turn has no list.
    private func presenceTodoList(_ presence: AgentPresence) -> IslandTodoList? {
        guard showTasks,
              let todoList = presence.currentMainTurn?.todoList,
              !todoList.items.isEmpty else {
            return nil
        }
        let items = todoList.items.enumerated().map { index, item in
            IslandTodoItem(id: index, content: item.content, status: item.status)
        }
        return IslandTodoList(
            summary: todoList.summary,
            items: items,
            completedCount: items.filter { $0.status == .completed }.count
        )
    }

    private func makeReadyCard(presence: AgentPresence, todoList: IslandTodoList?) -> IslandCard {
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .ready,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .ready,
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    private func makePlanApprovalCard(
        presence: AgentPresence,
        todoList: IslandTodoList?
    ) -> IslandCard {
        let planApprovals = presence.inputInbox.pendingPlanApprovals
        let items = planApprovals.map { plan in
            IslandPlanApprovalItem(
                request: plan,
                canWriteBack: plan.responseCapability == .writeBack
            )
        }
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .needsApproval,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .planApproval(IslandPlanApprovalBody(items: items)),
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    /// userAction (external-handling reminder) card: the main action is completed elsewhere; the Island only reminds and does not carry the action;
    /// jumping goes through the card header jump; with dismissOnly, a single button submits the cancel write-back.
    private func makeUserActionCard(
        presence: AgentPresence,
        todoList: IslandTodoList?
    ) -> IslandCard {
        let items = presence.inputInbox.pendingUserActions.map { action in
            IslandUserActionItem(
                request: action,
                canDismiss: action.responseCapability == .dismissOnly
            )
        }
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .needsApproval,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .userAction(IslandUserActionBody(items: items)),
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    private func makeApprovalCard(
        presence: AgentPresence,
        todoList: IslandTodoList?
    ) -> IslandCard {
        let approvals = presence.inputInbox.pendingApprovals
        let items = approvals.map { approval in
            IslandApprovalItem(
                request: approval,
                canWriteBack: approval.responseCapability == .writeBack
            )
        }
        let itemByID = Dictionary(uniqueKeysWithValues: items.map { ($0.request.id, $0) })
        let tools = mergedToolRows(
            approvals: approvals,
            runningTools: runningToolActivities(on: presence),
            itemByID: itemByID
        )
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .needsApproval,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .approval(
                IslandApprovalBody(
                    items: items,
                    approveAllCount: writeBackApprovals(in: presence).count
                )
            ),
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    private func makeAnswerCard(
        presence: AgentPresence,
        question: QuestionRequest,
        answeredQuestions: [QuestionID: String] = [:],
        todoList: IslandTodoList?
    ) -> IslandCard {
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .answer(question.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .needsAnswer,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .answer(
                IslandAnswerBody(
                    request: question,
                    canWriteBack: question.responseCapability == .writeBack,
                    answeredQuestions: answeredQuestions
                )
            ),
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    private func makeWorkingCard(presence: AgentPresence, todoList: IslandTodoList?) -> IslandCard {
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .working,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .working,
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: presence.currentMainTurn?.startedAt,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    private func makeTerminalCard(
        presence: AgentPresence,
        failed: Bool,
        todoList: IslandTodoList?
    ) -> IslandCard {
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        let text: String
        let body: IslandCardBody
        if failed {
            if case .failed(let completion) = presence.currentMainTurn?.state {
                text = completion.text ?? AppCopy.islandTurnFailed
            } else {
                text = AppCopy.islandTurnFailed
            }
            body = .failed(error: text)
        } else {
            if case .completed(let completion) = presence.currentMainTurn?.state {
                text = completion.text ?? AppCopy.islandDone
            } else {
                text = AppCopy.islandDone
            }
            body = .completed(reply: text)
        }
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: failed ? .failed : .completed,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: body,
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    /// aborted card (IDLE presentation): the badge goes from `.aborted` → "Idle", and the body is the same as ready
    /// (no INTERRUPTED text, no duration).
    private func makeAbortedCard(presence: AgentPresence, todoList: IslandTodoList?) -> IslandCard {
        let tools = activeTools(on: presence)
        let subs = subagentRows(on: presence)
        return IslandCard(
            id: .session(presence.id),
            sessionID: presence.id,
            product: presence.session.id.product,
            status: .aborted,
            taskPrompt: presence.currentMainTurn?.taskPrompt,
            body: .ready,
            toolCount: tools.count,
            subagentCount: subs.count,
            tools: tools,
            subagents: subs,
            todoList: todoList,
            jumpAnchor: presence.jumpAnchor,
            title: presence.session.title,
            workingDirectory: presence.session.workingDirectory,
            workStartedAt: nil,
            turnProgressText: presence.currentMainTurn?.progress?.text
        )
    }

    private func activeTools(on presence: AgentPresence) -> [IslandToolRow] {
        runningToolActivities(on: presence).map { makeToolRow($0, pendingApproval: nil) }
    }

    /// All `.running` tool activities of the current main turn (including blocking calls awaiting approval).
    private func runningToolActivities(on presence: AgentPresence) -> [ToolActivity] {
        guard let activities = presence.currentMainTurn?.activityLog.activities else { return [] }
        return activities.compactMap { activity in
            guard case .tool(let tool) = activity else { return nil }
            guard case .running = tool.state else { return nil }
            return tool
        }
    }

    /// Merged row list: standalone approvals (no matching tool) first in arrival order,
    /// then paired decision rows in approval arrival order, then the remaining pure running rows in activity order.
    /// Pairing key = domain binding `ToolActivity.approvalRequestID == ApprovalRequest.id`
    /// (Permission→Tool hard reference; see AgentObservationReducer.commitUserInput).
    private func mergedToolRows(
        approvals: [ApprovalRequest],
        runningTools: [ToolActivity],
        itemByID: [UserInputID: IslandApprovalItem]
    ) -> [IslandToolRow] {
        var rows: [IslandToolRow] = []
        rows.reserveCapacity(approvals.count + runningTools.count)
        var remaining = runningTools
        for approval in approvals {
            guard let item = itemByID[approval.id] else { continue }
            if let index = remaining.firstIndex(where: { $0.approvalRequestID == approval.id }) {
                let tool = remaining.remove(at: index)
                rows.append(makeToolRow(tool, pendingApproval: item))
            } else {
                // unbound: no matching PreToolUse, so the approval's own content becomes its own row.
                let (name, summary) = Self.toolLabels(approval.prompt.operation)
                rows.append(
                    IslandToolRow(
                        id: approval.id.requestKey,
                        name: name,
                        summary: summary,
                        pendingApproval: item
                    )
                )
            }
        }
        rows += remaining.map { makeToolRow($0, pendingApproval: nil) }
        return rows
    }

    private func makeToolRow(_ tool: ToolActivity, pendingApproval: IslandApprovalItem?) -> IslandToolRow {
        let (name, summary) = Self.toolLabels(tool.operation)
        return IslandToolRow(
            id: tool.id.activityKey,
            name: name,
            summary: summary,
            pendingApproval: pendingApproval
        )
    }

    private func subagentRows(on presence: AgentPresence) -> [IslandSubagentRow] {
        presence.activeSubagentTurns.values
            .sorted { $0.startedAt < $1.startedAt }
            .map { turn in
                let label = turn.role
                    ?? String(turn.id.turnKey.prefix(12))
                let detail: String
                if let tool = activeTools(onTurn: turn).first {
                    detail = AppCopy.islandWorkingTool(tool.name)
                } else {
                    detail = AppCopy.islandWorking
                }
                return IslandSubagentRow(id: turn.id, label: label, detail: detail)
            }
    }

    private func activeTools(onTurn turn: Turn) -> [IslandToolRow] {
        turn.activityLog.activities.compactMap { activity in
            guard case .tool(let tool) = activity else { return nil }
            guard case .running = tool.state else { return nil }
            let (name, summary) = Self.toolLabels(tool.operation)
            return IslandToolRow(
                id: tool.id.activityKey,
                name: name,
                summary: summary,
                pendingApproval: nil
            )
        }
    }

    private static func toolLabels(_ operation: AgentOperation) -> (String, String?) {
        switch operation {
        case .shell(let command):
            return ("shell", command)
        case .tool(let name, let inputSummary):
            return (name, inputSummary)
        case .mcpTool(let server, let tool, let inputSummary):
            // The server attribution goes into the tool row name (demo-server/ask_via_form), and the summary keeps the parameter overview.
            return ("\(server)/\(tool)", inputSummary)
        case .described(let text):
            return ("tool", text)
        }
    }
}
