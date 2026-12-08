import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

// file-length-exempt: one IPC route-ingress actor; its attempt/retry ledger shares the actor's lifecycle, and moving it out would expose private state or duplicate the snapshot-match logic.
/// Codex IPC lane ingress — the write-back capability upgrader for rollout-side sourceOnly questions.
///
/// Codex tool hooks do not carry a question reply handle; questions enter Presence via the rollout
/// (always sourceOnly). This actor consumes coordinator snapshots and, for the pending
/// sourceOnly codex questions in them, tries to obtain the JSON-RPC write-back handle in the IPC snapshot via `CodexIPCReplyPort`;
/// on a hit:
/// 1. register an IPC route in `AgentWritebackCoordinator`;
/// 2. replay a `.writeBack` question observation for the coordinator to reduce
///   (the capability merge of `UserInputActivity.merging` only upgrades, never downgrades, and the Island then shows the submit controls).
///
/// Connection reset (`connectionDidReset`) → `AgentWritebackCoordinator` revokes all IPC routes → for each inputID produce a
/// `ResponseRouteUnavailable` (capability downgrades back to sourceOnly) → re-resolution is allowed. A reset examined while the lane
/// is suspended is recorded as `.connectionResetIgnored` and revokes nothing: deactivation has already revoked the routes.
///
/// Failure policy: resolve/write-back failures are silent to the user — intentional behavior, only logged via `events`;
/// each inputID is tried once, with no polling retry (except connection reset — retrying is allowed after a reset).
public actor CodexIPCRouteIngress {

    private let port: any CodexIPCReplyPort
    private let routeRuntime: AgentWritebackCoordinator
    private weak var coordinator: AgentMonitorCoordinator?

    /// inputIDs for which resolution has been attempted (regardless of success or failure); prevents repeated triggering by snapshots.
    private var attempted: Set<UserInputID> = []

    /// A retryable channel failure (desktop socket absent / handshake failed) removes the input from
    /// `attempted`; this keeps the next attempt from firing on every snapshot.
    private var retryAfter: [UserInputID: Date] = [:]
    private let retryDelay: TimeInterval

    private var tasks: [Task<Void, Never>] = []
    private var isActive = false
    private var isStopped = false
    private var lifecycleGeneration: UInt64 = 0
    private var inFlightOperations = 0

    private let eventsContinuation: AsyncStream<CodexIPCLaneEvent>.Continuation
    public let events: AsyncStream<CodexIPCLaneEvent>

    public init(
        port: any CodexIPCReplyPort,
        routeRuntime: AgentWritebackCoordinator,
        retryDelay: TimeInterval = 10
    ) {
        self.port = port
        self.routeRuntime = routeRuntime
        self.retryDelay = retryDelay
        let (stream, continuation) = AsyncStream.makeStream(of: CodexIPCLaneEvent.self)
        self.events = stream
        self.eventsContinuation = continuation
    }

    /// Inject the coordinator (weak reference, to avoid a strong-reference cycle with coordinator→routeRuntime).
    /// Must be called before `activate()`.
    public func attach(_ coordinator: AgentMonitorCoordinator) {
        self.coordinator = coordinator
    }

    /// Subscribe to the coordinator snapshot stream and the IPC connection reset stream. Call once after attach;
    /// reviving after the terminal state crashes directly.
    public func activate() async {
        if isStopped {
            preconditionFailure("activate() after shutdown(): route ingress has terminated and cannot be revived")
        }
        if !tasks.isEmpty {
            isActive = true
            lifecycleGeneration &+= 1
            await processLatestSnapshot()
            return
        }
        isActive = true
        lifecycleGeneration &+= 1
        let coordinator = self.coordinator
        let port = self.port
        tasks.append(Task { [weak self] in
            guard let coordinator else { return }
            let snapshots = await coordinator.makeSnapshotStream()
            for await snapshot in snapshots {
                guard let self else { return }
                // A reset can be emitted while the lane is suspended.  Ignore
                // that event but keep the iterator alive for the next login;
                // returning here would permanently kill the consumer task.
                if let generation = await self.currentGeneration() {
                    await self.process(snapshot, generation: generation)
                }
            }
        })
        tasks.append(Task { [weak self, port] in
            for await _ in port.connectionDidReset {
                guard let self else { return }
                // Do not let a reset delivered during suspend terminate the
                // persistent reset consumer.  The active generation will handle
                // the next reset normally.
                guard let generation = await self.currentGeneration() else {
                    // Suspended: deactivation has already revoked every route, so there is nothing to handle. The record says the reset
                    // was seen: this consumer takes an event in a turn of its own, so nothing outside can tell when it has been examined.
                    eventsContinuation.yield(.connectionResetIgnored)
                    continue
                }
                await self.handleConnectionReset(generation: generation)
            }
        })

        // The snapshot stream is persistent and does not replay on every resume.
        // Scan the coordinator's latest snapshot once so pending sourceOnly
        // questions can regain an IPC route immediately after reactivation.
        await processLatestSnapshot()
    }

    private func processLatestSnapshot() async {
        guard let generation = currentGeneration(), let snapshot = await coordinator?.latestSnapshot() else {
            return
        }
        await process(snapshot, generation: generation)
    }

    /// Gate disabled: pause the current subscriptions; keep the single consumer and diagnostic stream, and resume after reactivation.
    public func deactivate() async {
        isActive = false
        lifecycleGeneration &+= 1
        attempted.removeAll()
        retryAfter.removeAll()
        while inFlightOperations > 0 {
            await Task.yield()
        }
    }

    /// Exit path: cancel the subscription tasks and end the diagnostic event stream (the consumer Task finishes with it,
    /// and does not remain suspended holding this actor after shutdown()). Idempotent.
    public func shutdown() async {
        isStopped = true
        await deactivate()
        let tasks = tasks
        self.tasks.removeAll()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        eventsContinuation.finish()
    }

    // MARK: - Snapshot scan

    private struct PendingQuestion {
        let inputID: UserInputID
        let request: QuestionRequest
        let cwd: String?
    }

    private func process(_ snapshot: AgentMonitorSnapshot, generation: UInt64) async {
        guard isCurrent(generation) else { return }
        inFlightOperations += 1
        defer { inFlightOperations -= 1 }

        // attempted keeps only entries "still pending in the current snapshot": questions that are resolved / whose session vanished
        // are naturally evicted here, avoiding grow-only behavior in long runs (a connection reset goes through an explicit subtract).
        var pendingInputIDs: Set<UserInputID> = []
        var byConversation: [String: [PendingQuestion]] = [:]
        var asyncByConversation: [String: [PendingQuestion]] = [:]
        for (_, presence) in snapshot.presences {
            guard presence.id.product == .codex else { continue }
            for (_, turn) in presence.turns {
                for activity in turn.activityLog.activities {
                    guard case .userInput(let input) = activity, input.isPending else { continue }
                    pendingInputIDs.insert(input.id)
                    guard case .question(let request) = input.request,
                          request.responseCapability == .sourceOnly,
                          !attempted.contains(input.id),
                          (retryAfter[input.id] ?? .distantPast) <= Date()
                    else { continue }
                    if case .assistantMessage = request.anchor {
                        // An async question has no pending server request: write-back handle = conversation + cwd.
                        asyncByConversation[presence.id.productSessionID, default: []].append(
                            PendingQuestion(
                                inputID: input.id, request: request,
                                cwd: presence.session.workingDirectory
                            )
                        )
                    } else {
                        byConversation[presence.id.productSessionID, default: []].append(
                            PendingQuestion(inputID: input.id, request: request, cwd: nil)
                        )
                    }
                }
            }
        }
        // conversation = SessionID.productSessionID (the thread id of the main-turn rollout).
        // A subagent-turn session reuses parentThreadID: the snapshot cannot match, so it naturally stays sourceOnly.
        attempted.formIntersection(pendingInputIDs)
        retryAfter = retryAfter.filter { pendingInputIDs.contains($0.key) }
        for (conversationID, pending) in byConversation {
            guard isCurrent(generation) else { return }
            await resolve(conversationID: conversationID, pending: pending, generation: generation)
        }
        for (conversationID, pending) in asyncByConversation {
            guard isCurrent(generation) else { return }
            await resolveSteer(
                conversationID: conversationID, pending: pending, generation: generation
            )
        }
    }

    /// Async question (message anchor) write-back upgrade: it is enough for following to swap a snapshot proving the session reachable (no need to match a pending
    /// request), and the cwd is taken from the presence working directory to construct restoreMessage.
    private func resolveSteer(
        conversationID: String,
        pending: [PendingQuestion],
        generation: UInt64
    ) async {
        guard isCurrent(generation) else { return }
        for item in pending {
            attempted.insert(item.inputID)
        }
        do {
            _ = try await port.pendingQuestions(conversationID: conversationID)
            guard isCurrent(generation) else { return }
            var registeredAny = false
            for item in pending {
                guard isCurrent(generation) else { return }
                guard let cwd = item.cwd, !cwd.isEmpty else {
                    eventsContinuation.yield(
                        .resolveFailed(requestKey: item.inputID.requestKey, reason: .missingWorkingDirectory)
                    )
                    continue
                }
                let route = CodexIPCSteerRoute(
                    conversationID: conversationID,
                    cwd: cwd,
                    questionTextsByKey: Dictionary(
                        uniqueKeysWithValues: item.request.prompt.questions.map {
                            ($0.id.questionKey, $0.text)
                        }
                    )
                )
                guard await routeRuntime.registerSteerRoute(for: item.inputID, route: route) else {
                    eventsContinuation.yield(
                        .resolveFailed(requestKey: item.inputID.requestKey, reason: .routeConflict)
                    )
                    continue
                }
                registeredAny = true
                retryAfter.removeValue(forKey: item.inputID)
                eventsContinuation.yield(
                    .routeRegistered(conversationID: conversationID, requestKey: item.inputID.requestKey)
                )
                guard isCurrent(generation) else { return }
                await coordinator?.ingest([Self.upgradedObservation(
                    from: item.request, observedAt: Date()
                )])
            }
            if !registeredAny, !(await routeRuntime.hasIpcRoutes(conversationID: conversationID)) {
                guard isCurrent(generation) else { return }
                await port.unfollow(conversationID: conversationID)
            }
        } catch {
            guard isCurrent(generation) else { return }
            markRetryableFailure(error, pending: pending)
            eventsContinuation.yield(
                .resolveFailed(
                    requestKey: pending.first?.inputID.requestKey ?? conversationID,
                    reason: .port(error)
                )
            )
            guard isCurrent(generation) else { return }
            if !(await routeRuntime.hasIpcRoutes(conversationID: conversationID)) {
                guard isCurrent(generation) else { return }
                await port.unfollow(conversationID: conversationID)
            }
        }
    }

    private func resolve(
        conversationID: String,
        pending: [PendingQuestion],
        generation: UInt64
    ) async {
        guard isCurrent(generation) else { return }
        for item in pending {
            attempted.insert(item.inputID)
        }
        do {
            let available = try await port.pendingQuestions(conversationID: conversationID)
            guard isCurrent(generation) else { return }
            var registeredAny = false
            for item in pending {
                guard isCurrent(generation) else { return }
                guard let match = Self.matchingPendingRequest(for: item.request, in: available) else {
                    eventsContinuation.yield(
                        .resolveFailed(requestKey: item.inputID.requestKey, reason: .questionMismatch)
                    )
                    continue
                }
                let route = Self.route(from: match, request: item.request)
                guard await routeRuntime.registerIpcRoute(for: item.inputID, route: route) else {
                    eventsContinuation.yield(
                        .resolveFailed(requestKey: item.inputID.requestKey, reason: .routeConflict)
                    )
                    continue
                }
                registeredAny = true
                retryAfter.removeValue(forKey: item.inputID)
                eventsContinuation.yield(
                    .routeRegistered(conversationID: conversationID, requestKey: item.inputID.requestKey)
                )
                guard isCurrent(generation) else { return }
                await coordinator?.ingest([Self.upgradedObservation(
                    from: item.request, observedAt: Date()
                )])
            }
            // Nothing gained this round and the session has no live route anyway → release the follow,
            // so an ineffective follower does not keep receiving snapshot broadcasts.
            if !registeredAny, !(await routeRuntime.hasIpcRoutes(conversationID: conversationID)) {
                guard isCurrent(generation) else { return }
                await port.unfollow(conversationID: conversationID)
            }
        } catch {
            guard isCurrent(generation) else { return }
            markRetryableFailure(error, pending: pending)
            eventsContinuation.yield(
                .resolveFailed(
                    requestKey: pending.first?.inputID.requestKey ?? conversationID,
                    reason: .port(error)
                )
            )
            // pendingQuestions may fail after already following (e.g., snapshot timeout) — release likewise.
            guard isCurrent(generation) else { return }
            if !(await routeRuntime.hasIpcRoutes(conversationID: conversationID)) {
                guard isCurrent(generation) else { return }
                await port.unfollow(conversationID: conversationID)
            }
        }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        isActive && !isStopped && lifecycleGeneration == generation
    }

    private func currentGeneration() -> UInt64? {
        guard isActive, !isStopped else { return nil }
        return lifecycleGeneration
    }

    // MARK: - Connection reset

    private func handleConnectionReset(generation: UInt64) async {
        guard isCurrent(generation) else { return }
        inFlightOperations += 1
        defer { inFlightOperations -= 1 }
        let removed = await routeRuntime.removeIpcRoutes()
        guard isCurrent(generation) else { return }
        eventsContinuation.yield(.connectionReset(removedRouteCount: removed.count))
        guard !removed.isEmpty else { return }
        let detectedAt = Date()
        for inputID in removed {
            guard isCurrent(generation) else { return }
            await coordinator?.ingest(
                ResponseRouteUnavailable(
                    sessionID: inputID.sessionID,
                    inputID: inputID,
                    detectedAt: detectedAt
                )
            )
        }
        // Revoked routes are allowed to be re-resolved on the new connection.
        guard isCurrent(generation) else { return }
        attempted.subtract(removed)
        for inputID in removed { retryAfter.removeValue(forKey: inputID) }
    }

    /// A missing socket / failed handshake means the desktop channel is not up yet. Unlike a reset,
    /// `CodexIPCReplyClient` tears down without emitting `connectionDidReset`; without this the inputID
    /// stays in `attempted` and the question never becomes writable again. Allow a bounded retry.
    private func markRetryableFailure(_ error: Error, pending: [PendingQuestion]) {
        guard let error = error as? CodexIPCReplyError else { return }
        switch error {
        case .socketUnavailable, .handshakeFailed:
            let retryAt = Date().addingTimeInterval(retryDelay)
            for item in pending {
                attempted.remove(item.inputID)
                retryAfter[item.inputID] = retryAt
            }
        case .snapshotTimeout, .connectionLost, .submitFailed:
            // The session does not belong to the desktop, the reset path handles the loss, or the
            // connection is alive and the rejection is retryable by the user — none is a channel-absent retry.
            break
        }
    }

    // MARK: - Snapshot ↔ Presence matching

    /// Matching of a snapshot pending request to a rollout question: the questionKey sets are exactly equal
    /// (the parameters of the same request_user_input call, same source on both sides).
    private static func matchingPendingRequest(
        for request: QuestionRequest,
        in available: [CodexIPCPendingQuestionRequest]
    ) -> CodexIPCPendingQuestionRequest? {
        let questionKeys = Set(request.prompt.questions.map { $0.id.questionKey })
        return available.first { candidate in
            Set(candidate.questions.map(\.id)) == questionKeys
        }
    }

    /// Synthesize the route source of truth for `AgentWritebackCoordinator` from the snapshot handle + the Presence question.
    /// optionKey→label is taken from the Presence-side options (the write-back payload needs labels, while the submission only has optionKey).
    private static func route(
        from match: CodexIPCPendingQuestionRequest,
        request: QuestionRequest
    ) -> CodexIPCQuestionRoute {
        let questions = request.prompt.questions.map { item -> CodexIPCQuestionRoute.Question in
            var labelsByKey: [String: String] = [:]
            switch item.answerMode {
            case .freeText:
                break
            case .singleChoice(let options), .multipleChoice(let options):
                for option in options {
                    labelsByKey[option.id.optionKey] = option.label
                }
            }
            return CodexIPCQuestionRoute.Question(
                questionKey: item.id.questionKey,
                optionLabelsByKey: labelsByKey
            )
        }
        return CodexIPCQuestionRoute(
            conversationID: match.conversationID,
            requestID: match.requestID,
            questions: questions
        )
    }

    /// Replay the question request in Presence as a `.writeBack` observation.
    /// evidence keeps `.persistedRecord`: same source and same priority as the rollout side,
    /// and the capability upgrade only relies on the capability merge of `merging` (only upgrades, never downgrades).
    private static func upgradedObservation(
        from request: QuestionRequest,
        observedAt: Date
    ) -> AgentObservation {
        AgentObservation(
            sessionID: request.id.sessionID,
            occurredAt: request.requestedAt,
            observedAt: observedAt,
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: request.id.turnID.turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: request.id.requestKey,
                        kind: .question,
                        update: .requested(
                            .question(
                                QuestionRequestObservation(
                                    anchor: request.anchor,
                                    responseCapability: .writeBack,
                                    prompt: promptObservation(from: request.prompt)
                                )
                            )
                        )
                    )
                )
            )
        )
    }

    private static func promptObservation(
        from prompt: QuestionPrompt
    ) -> QuestionPromptObservation {
        QuestionPromptObservation(
            context: prompt.context,
            questions: prompt.questions.map { item in
                QuestionItemObservation(
                    questionKey: item.id.questionKey,
                    header: item.header,
                    text: item.text,
                    answerMode: modeObservation(from: item.answerMode)
                )
            }
        )
    }

    private static func modeObservation(
        from mode: QuestionAnswerMode
    ) -> QuestionAnswerModeObservation {
        switch mode {
        case .freeText:
            return .freeText
        case .singleChoice(let options):
            return .singleChoice(options: options.map(optionObservation))
        case .multipleChoice(let options):
            return .multipleChoice(options: options.map(optionObservation))
        }
    }

    private static func optionObservation(
        _ option: QuestionOption
    ) -> QuestionOptionObservation {
        QuestionOptionObservation(
            optionKey: option.id.optionKey,
            label: option.label,
            description: option.description,
            allowsFreeform: option.allowsFreeform
        )
    }
}
