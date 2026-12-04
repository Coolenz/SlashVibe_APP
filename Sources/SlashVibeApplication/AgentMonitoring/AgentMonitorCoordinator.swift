import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// The single serial owner of Agent Monitor: holds the Registry source of truth, calls each reducer, executes effects,
/// and publishes only one consolidated snapshot per mutation (docs/architecture/state-and-data-flow.md, "One mutation, one publish").
///
/// It is an actor — all ingest / submit / dismiss entry points are naturally serial, so the registry needs no extra lock.
/// Reducers are pure functions; this actor threads the registry through, accumulates effects, executes side effects, and publishes snapshots.
/// Lifecycle principle: a recoverable suspend only stops active work and does not reject data that has already entered the source stream;
/// terminal shutdown must drain the consumer after the producer finishes, and only then close the snapshot stream.
public actor AgentMonitorCoordinator {

    private var registry = AgentPresenceIndex()

    private let drainPort: UserInputRouteDrain
    private let completionPort: CompletionNotifier
    private let writebackPort: UserInputWritebackPort
    private let jumpPort: JumpAnchorExecutionPort

    /// Process start time query (design/perception.md "Zombie-turn check"): Composition
    /// injects the Infrastructure implementation (`ProcessStartTime.query`), consumed by zombie-turn death judgment.
    private let processLaunchTime: @Sendable (Int32) -> ProcessLaunchTimeQuery

    /// Multi-subscriber fan-out: Island / diagnostics each call `makeSnapshotStream()` and do not preempt each other.
    private var snapshotContinuations: [UUID: AsyncStream<AgentMonitorSnapshot>.Continuation] = [:]

    /// Write-back pipeline diagnostic event stream (Composition consumes it into the agent log; see `AgentWritebackEvent`).
    private let writebackContinuation: AsyncStream<AgentWritebackEvent>.Continuation
    public let writebackEvents: AsyncStream<AgentWritebackEvent>

    /// The most recently published snapshot. A new subscriber receives the current state immediately on joining,
    /// avoiding losing existing data when the subscription is later than ingest → publishSnapshot.
    private var latestPublishedSnapshot: AgentMonitorSnapshot?

    /// Subscription tasks of attached observation sources; held to keep them alive.
    private var sourceTasks: [Task<Void, Never>] = []
    private var attachedSourceIDs: Set<ObjectIdentifier> = []

    /// `shutdown()` has started: new source attaches are rejected, but the existing source
    /// consumers can still reduce batches that were already yielded.
    private var isShuttingDown = false
    /// Terminal state: set after the existing source streams are drained; only after this does every ingest become a no-op.
    private var isTerminated = false

    public init(
        drainPort: UserInputRouteDrain,
        completionPort: CompletionNotifier,
        writebackPort: UserInputWritebackPort,
        jumpPort: JumpAnchorExecutionPort,
        processLaunchTime: @escaping @Sendable (Int32) -> ProcessLaunchTimeQuery = { _ in .unknown }
    ) {
        self.drainPort = drainPort
        self.completionPort = completionPort
        self.writebackPort = writebackPort
        self.jumpPort = jumpPort
        self.processLaunchTime = processLaunchTime
        let (events, continuation) = AsyncStream.makeStream(of: AgentWritebackEvent.self)
        self.writebackEvents = events
        self.writebackContinuation = continuation
    }

    /// Create a new snapshot subscription stream. Each call returns an independent stream that can be consumed in parallel.
    /// A new subscriber immediately receives `latestSnapshot` (if any) and does not miss data from before the subscription.
    public func makeSnapshotStream() -> AsyncStream<AgentMonitorSnapshot> {
        let id = UUID()
        let initial = latestPublishedSnapshot
        return AsyncStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
            snapshotContinuations[id] = continuation
            continuation.onTermination = { [weak self] _ in
                Task { await self?.removeSnapshotContinuation(id) }
            }
            if let initial {
                continuation.yield(initial)
            }
        }
    }

    private func removeSnapshotContinuation(_ id: UUID) {
        snapshotContinuations.removeValue(forKey: id)
    }

    /// Return the most recently published snapshot, for a pausable bridge consumer to do one
    /// reconcile on resume. It only reads existing aggregate state and triggers no new reduction or side effects.
    public func latestSnapshot() -> AgentMonitorSnapshot? {
        latestPublishedSnapshot
    }

    // MARK: - Ingest (observations)

    /// Subscribe to an `AgentObservationSource`: hand each batch to `ingest(_:)` for reduction in arrival order.
    /// `AgentMonitorBridgeIngress` and the rollout ingresses (`CodexRolloutIngress` / `ClaudeTranscriptIngress`) all attach through this entry point; arbitration
    /// among multiple sources is done automatically by the reducer using evidence + priority.
    public func attach(_ source: AgentObservationSource) {
        guard !isShuttingDown else { return }
        let sourceID = ObjectIdentifier(source as AnyObject)
        guard attachedSourceIDs.insert(sourceID).inserted else { return }
        let task = Task { [weak self] in
            for await batch in source.batches {
                guard let self else { return }
                await self.ingest(batch)
            }
        }
        sourceTasks.append(task)
    }

    /// Reduce a whole batch of observations (the bridge ingress has already ordered them Session→Turn→Activity).
    /// Reduce one by one, thread the registry through, accumulate effects, and finally execute + publish once.
    public func ingest(_ batch: [AgentObservation], invalidatingRoutes inputIDs: [UserInputID] = []) async {
        guard !isTerminated else { return }
        var effects: [AgentMonitorEffect] = []
        for id in inputIDs {
            let reduction = RouteUnavailableReducer.reduce(
                ResponseRouteUnavailable(sessionID: id.sessionID, inputID: id, detectedAt: now()), in: registry
            )
            registry = reduction.registry
            effects.append(contentsOf: reduction.effects)
        }
        for observation in batch {
            let reduction = AgentObservationReducer.reduce(observation, in: registry)
            registry = reduction.registry
            effects.append(contentsOf: reduction.effects)
        }
        await executeEffects(effects)
        publishSnapshot()
    }

    // MARK: - Ingest (non-observation inputs)

    public func ingest(_ unavailable: ResponseRouteUnavailable) async {
        guard !isTerminated else { return }
        let reduction = RouteUnavailableReducer.reduce(unavailable, in: registry)
        registry = reduction.registry
        await executeEffects(reduction.effects)
        publishSnapshot()
    }

    /// Process liveness probe batch entry point. Delivered per round by the liveness scanner (`SessionLivenessScanner`)
    /// (the producer emits merged alive / absent / frozen judgments by scan domain = tool-reachable domain, with the same batch
    /// sharing the tick time): reduce one by one, with effects and publishing closed out per batch — one publish per probe round.
    public func ingest(_ batch: [SessionLivenessEvent]) async {
        guard !isTerminated else { return }
        var effects: [AgentMonitorEffect] = []
        for liveness in batch {
            let reduction = LivenessReducer.reduce(liveness, in: registry, launchTimeOf: processLaunchTime)
            registry = reduction.registry
            effects.append(contentsOf: reduction.effects)
        }
        await executeEffects(effects)
        publishSnapshot()
    }

    // MARK: - Writeback (Application → AgentWritebackCoordinator)

    public func submit(_ submission: ApprovalSubmission) async throws {
        let sourceManaged: Bool = {
            guard case .present(let presence, _) = registry.sessions[submission.requestID.sessionID],
                  case .userInput(let input)? = presence.turns[submission.requestID.turnID]?.activityLog.activities.first(where: { $0.id == submission.requestID.activityID }),
                  case .approval(let request) = input.request else { return false }
            return request.resolutionAuthority == .source
        }()
        do {
            try await writebackPort.submit(submission)
            emitWriteback(.approval, requestKey: submission.requestID.requestKey, stage: .submitted)
        } catch UserInputWritebackError.routeUnavailable {
            emitWriteback(.approval, requestKey: submission.requestID.requestKey, stage: .routeUnavailable)
            await ingest(ResponseRouteUnavailable(
                sessionID: submission.requestID.sessionID,
                inputID: submission.requestID,
                detectedAt: now()
            ))
            throw UserInputWritebackError.routeUnavailable
        } catch {
            emitWriteback(.approval, requestKey: submission.requestID.requestKey, stage: .transportFailed)
            throw error
        }
        // The desktop acknowledges delivery, not a decision. Its request stream closes the card.
        if sourceManaged {
            await invalidateRoutes([submission.requestID])
            return
        }
        let resolution = UserInputResolution.approval(
            decision: submission.decision, at: now()
        )
        await resolveAndDrain(requestID: submission.requestID, resolution: resolution)
    }

    public func submit(_ submission: QuestionSubmission) async throws {
        let answered: [QuestionAnswersObservation.Answer]
        do {
            answered = try await writebackPort.submit(submission)
            emitWriteback(.question, requestKey: submission.requestID.requestKey, stage: .submitted)
        } catch UserInputWritebackError.routeUnavailable {
            emitWriteback(.question, requestKey: submission.requestID.requestKey, stage: .routeUnavailable)
            await ingest(ResponseRouteUnavailable(
                sessionID: submission.requestID.sessionID,
                inputID: submission.requestID,
                detectedAt: now()
            ))
            throw UserInputWritebackError.routeUnavailable
        } catch {
            emitWriteback(.question, requestKey: submission.requestID.requestKey, stage: .transportFailed)
            throw error
        }
        if isAsyncAnchoredQuestion(submission.requestID) {
            // Async question: on successful submission → optimistic per-question bookkeeping (no reconciliation); when all questions have answers
            // the reducer closes the card and drains automatically. Closing the card as a fallback at the turn's terminal state is guaranteed by existing invariants.
            await ingestOptimisticQuestionAnswers(submission, answered: answered)
            return
        }
        let resolution = UserInputResolution.questionAnswered(at: now())
        await resolveAndDrain(requestID: submission.requestID, resolution: resolution)
    }

    /// Async question (message anchor) judgment: after a successful write-back, go through per-question bookkeeping instead of resolving the whole request.
    private func isAsyncAnchoredQuestion(_ inputID: UserInputID) -> Bool {
        guard case .present(let presence, _) = registry.sessions[inputID.sessionID],
              let turn = presence.turns[inputID.turnID] else {
            return false
        }
        for activity in turn.activityLog.activities {
            guard case .userInput(let input) = activity, input.id == inputID,
                  case .question(let question) = input.request,
                  case .assistantMessage = question.anchor else {
                continue
            }
            return true
        }
        return false
    }

    /// Mark the questions of this submission as answered (the answer text comes from the same-source translation receipt of the write-back port — the coordination layer
    /// does not translate the provider wire format).
    private func ingestOptimisticQuestionAnswers(
        _ submission: QuestionSubmission,
        answered: [QuestionAnswersObservation.Answer]
    ) async {
        guard !answered.isEmpty else { return }
        let inputID = submission.requestID
        let observation = AgentObservation(
            sessionID: inputID.sessionID,
            occurredAt: now(),
            observedAt: now(),
            evidence: .persistedRecord,
            payload: .activity(
                turnKey: inputID.turnID.turnKey,
                observation: .userInput(
                    UserInputActivityObservation(
                        requestKey: inputID.requestKey,
                        kind: .question,
                        update: .questionAnswers(QuestionAnswersObservation(answers: answered))
                    )
                )
            )
        )
        await ingest([observation])
    }

    /// After a successful PlanApproval write-back, only mark `.resolvedAtSource`: Presence does not store the specific response
    /// choice, and the two-state lifecycle is uniformly closed with `resolvedAtSource`.
    public func submit(_ submission: PlanApprovalSubmission) async throws {
        do {
            try await writebackPort.submit(submission)
            emitWriteback(.planApproval, requestKey: submission.requestID.requestKey, stage: .submitted)
        } catch UserInputWritebackError.routeUnavailable {
            emitWriteback(.planApproval, requestKey: submission.requestID.requestKey, stage: .routeUnavailable)
            await ingest(ResponseRouteUnavailable(
                sessionID: submission.requestID.sessionID,
                inputID: submission.requestID,
                detectedAt: now()
            ))
            throw UserInputWritebackError.routeUnavailable
        } catch {
            emitWriteback(.planApproval, requestKey: submission.requestID.requestKey, stage: .transportFailed)
            throw error
        }
        let resolution = UserInputResolution.resolvedAtSource(at: now())
        await resolveAndDrain(requestID: submission.requestID, resolution: resolution)
    }

    /// userAction dismiss write-back: the action takes the request default (form→decline, original-app verification→cancel),
    /// consumed by a single UI button. On successful submission → optimistically record `.userActionDismissed` (`{ok:true}` only means
    /// dispatched; verified by the request disappearing from the snapshot, codex-contracts.md "Cross-channel correlation and response").
    public func submitUserActionDismissal(_ request: UserActionRequest) async throws {
        let dismissal = try UserActionDismissal(
            request: request, action: request.defaultDismissalAction
        )
        do {
            try await writebackPort.submit(dismissal)
            emitWriteback(.userAction, requestKey: dismissal.requestID.requestKey, stage: .submitted)
        } catch UserInputWritebackError.routeUnavailable {
            emitWriteback(.userAction, requestKey: dismissal.requestID.requestKey, stage: .routeUnavailable)
            await ingest(ResponseRouteUnavailable(
                sessionID: dismissal.requestID.sessionID,
                inputID: dismissal.requestID,
                detectedAt: now()
            ))
            throw UserInputWritebackError.routeUnavailable
        } catch {
            emitWriteback(.userAction, requestKey: dismissal.requestID.requestKey, stage: .transportFailed)
            throw error
        }
        let resolution = UserInputResolution.userActionDismissed(
            action: dismissal.action, at: now()
        )
        await resolveAndDrain(requestID: dismissal.requestID, resolution: resolution)
    }

    /// Write-back results go into the diagnostic event stream (single subscription; with no consumer the yield is simply discarded and does not affect the main path).
    private func emitWriteback(
        _ kind: UserInputKind,
        requestKey: String,
        stage: AgentWritebackEvent.Stage
    ) {
        writebackContinuation.yield(
            AgentWritebackEvent(kind: kind, requestKey: requestKey, stage: stage)
        )
    }

    private func resolveAndDrain(
        requestID: UserInputID,
        resolution: UserInputResolution
    ) async {
        guard case .present(var presence, let observationState) = registry.sessions[requestID.sessionID],
              let turn = presence.turns[requestID.turnID] else {
            await drainPort.drain(requestIDs: [requestID])
            publishSnapshot()
            return
        }

        var log = turn.activityLog
        let didResolve = log.resolveUserInput(id: requestID, resolution: resolution)
        var nextTurn = turn
        nextTurn.activityLog = log
        presence = presence.replacingTurn(nextTurn)

        if didResolve {
            registry.upsert(presence: presence, state: observationState)
        }
        await drainPort.drain(requestIDs: [requestID])
        publishSnapshot()
    }

    // MARK: - Jump anchor

    public func openJumpAnchor(_ anchor: JumpAnchor) async throws {
        try await jumpPort.open(anchor)
    }

    // MARK: - Lifecycle

    /// Revoke registered response routes when the lifecycle is deactivated. After deactivation the writeBack capability in the Registry
    /// must still be downgraded to sourceOnly, so the UI does not keep write-back handles that no longer exist.
    public func invalidateRoutes(_ inputIDs: [UserInputID], detectedAt: Date = Date()) async {
        guard !isTerminated, !inputIDs.isEmpty else { return }
        var didChange = false
        for inputID in inputIDs {
            let reduction = RouteUnavailableReducer.reduce(
                ResponseRouteUnavailable(
                    sessionID: inputID.sessionID,
                    inputID: inputID,
                    detectedAt: detectedAt
                ),
                in: registry
            )
            if reduction.registry != registry {
                didChange = true
                registry = reduction.registry
            }
        }
        if didChange {
            publishSnapshot()
        }
    }

    /// Exit path: Composition must first stop and finish all source streams. This method waits for the
    /// consumers to read EOF naturally; only after all buffered batches are reduced does it end the outward stream and enter the terminal state.
    /// Idempotent; after it returns `ingest` is a no-op.
    public func shutdown() async {
        guard !isShuttingDown else { return }
        isShuttingDown = true
        let tasks = sourceTasks
        // No cancel: AsyncStream.finish() delivers buffered elements before ending the iterator; waiting for the task to
        // complete naturally is the drain barrier of terminal shutdown.
        for task in tasks { await task.value }
        isTerminated = true
        sourceTasks.removeAll()
        for continuation in snapshotContinuations.values {
            continuation.finish()
        }
        snapshotContinuations.removeAll()
        writebackContinuation.finish()
    }

    // MARK: - Internals

    private func executeEffects(_ effects: [AgentMonitorEffect]) async {
        for effect in effects {
            switch effect {
            case .drainResponseRoutes(let requestIDs):
                await drainPort.drain(requestIDs: requestIDs)
            case .upsertCompletion(let presence):
                await completionPort.upsert(presence: presence)
            case .removeCompletion(let turnID):
                await completionPort.remove(turnID: turnID)
            }
        }
    }

    private func publishSnapshot() {
        let snapshot = AgentMonitorSnapshot(
            presences: registry.shownPresences
        )
        latestPublishedSnapshot = snapshot
        for continuation in snapshotContinuations.values {
            continuation.yield(snapshot)
        }
    }

    private func now() -> Date { Date() }
}
