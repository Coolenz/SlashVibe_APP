import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Bridge ingress serial owner (shared by the hook ingestion chain and the outbound write-back chain).
///
/// Sits between `HookTransport` and `AgentMonitorCoordinator`: processes serially in frame arrival order —
/// calls the provider adapter (`CodexObservationAdapter` / `ClaudeObservationAdapter`) to parse raw hook frames into ordered `AgentObservation`s; for `.writeBack`
/// userInput requests it first atomically registers a route in `AgentWritebackCoordinator` (bound to the frame's connectionID),
/// and a conflict rejects the whole frame; on success the whole batch is handed to the coordinator for reduction. When the adapter rejects a whole frame, only
/// `frameID` + a readable reason are recorded (not the raw payload), exposed through `rejections` and then discarded.
///
/// disconnect: subscribe to the transport's `connectionLost` → `AgentWritebackCoordinator` removes all routes of that connection → for each revoked inputID
/// produce a `ResponseRouteUnavailable` for the coordinator to reduce.
///
/// Serialism: this actor isolates all frame processing and route registration; the coordinator is itself an actor and further
/// serializes reduction. Adapters are stateless pure functions; the Pre→Permission binding state is maintained across frames by the
/// `HookToolPermissionBinder` held by this actor.
///
/// Approval yield follows the provider-declared `HookLanePolicy` (injected lane by
/// lane from Composition); yielded approvals never enter the binder or Presence and
/// the blocking frame is answered with empty stdout — no decision. Blocking frames
/// that register no route release the connection: no unowned relay may remain
/// waiting, for any provider.
public actor AgentMonitorBridgeIngress {

    private weak var coordinator: AgentMonitorCoordinator?
    private let routeRuntime: AgentWritebackCoordinator
    private let lanes: [AgentProduct: HookLaneConfiguration]
    private let ancestryLog: (@Sendable (AgentProduct, String, ProcessAncestry) -> Void)?
    private var permissionBinder = HookToolPermissionBinder()
    private var elicitationPairers: [AgentProduct: HookElicitationPairer] = [:]
    private let rejectionContinuation: AsyncStream<HookAdapterRejection>.Continuation
    public let rejections: AsyncStream<HookAdapterRejection>
    private let yieldContinuation: AsyncStream<HookLaneYieldEvent>.Continuation
    public let yieldEvents: AsyncStream<HookLaneYieldEvent>

    /// Transport subscription tasks that have been attached; held to keep them alive.
    private var transportTasks: [Task<Void, Never>] = []
    private var modeTask: Task<Void, Never>?
    private var isActive = false
    private var isStopped = false
    private var lifecycleGeneration: UInt64 = 0
    private var inFlightHandlers = 0

    public init(
        routeRuntime: AgentWritebackCoordinator,
        lanes: [AgentProduct: HookLaneConfiguration],
        ancestryLog: (@Sendable (AgentProduct, String, ProcessAncestry) -> Void)? = nil
    ) {
        self.routeRuntime = routeRuntime
        self.lanes = lanes
        self.ancestryLog = ancestryLog
        for (product, lane) in lanes where lane.pairingMechanisms.contains(.elicitationBatch) {
            elicitationPairers[product] = HookElicitationPairer()
        }
        let (stream, continuation) = AsyncStream.makeStream(of: HookAdapterRejection.self)
        self.rejections = stream
        self.rejectionContinuation = continuation
        let (yieldStream, yieldContinuation) = AsyncStream.makeStream(of: HookLaneYieldEvent.self)
        self.yieldEvents = yieldStream
        self.yieldContinuation = yieldContinuation
    }

    /// Inject the coordinator (weak reference, to avoid a strong-reference cycle with coordinator→routeRuntime).
    public func attach(_ coordinator: AgentMonitorCoordinator) {
        self.coordinator = coordinator
        if modeTask == nil {
            modeTask = Task { [weak self, weak coordinator] in
                guard let coordinator else { return }
                for await _ in await coordinator.makeSnapshotStream() {
                    await self?.releaseAutoReviewedHooks()
                }
            }
        }
    }

    /// Subscribe to the `frames` stream and the `connectionLost` stream of `HookTransport`.
    /// Per frame: adapter parses → atomically registers a route for `.writeBack` requests → a conflict rejects the whole frame → deliver to the coordinator.
    /// Per disconnect: `AgentWritebackCoordinator` removes routes → for each revoked inputID produce a route-unavailable for the coordinator.
    public func attach(_ transport: any HookFrameSource) {
        if isStopped {
            preconditionFailure("attach() after shutdown(): bridge ingress has terminated and cannot be revived")
        }
        if !transportTasks.isEmpty {
            isActive = true
            lifecycleGeneration &+= 1
            return
        }
        isActive = true
        lifecycleGeneration &+= 1
        let frameTask = Task { [weak self] in
            let stream = transport.frames
            for await (connectionID, frame) in stream {
                guard let self else { return }
                // `deactivate()` deliberately keeps this consumer alive so the same
                // AsyncStream iterator can be reused after reactivation.  A frame
                // emitted while deactivated is stale and must be ignored, but it
                // must not terminate the consumer (otherwise the next login would
                // have no hook lane at all).
                if let generation = await self.currentGeneration() {
                    await self.ingestTransportFrame(frame, on: connectionID, generation: generation)
                }
            }
        }
        transportTasks.append(frameTask)

        let lostTask = Task { [weak self] in
            let stream = transport.connectionLost
            for await connectionID in stream {
                guard let self else { return }
                // Ignore disconnect notifications from a deactivated generation,
                // while continuing to wait for the next active generation.
                if let generation = await self.currentGeneration() {
                    await self.handleConnectionLost(connectionID, generation: generation)
                }
            }
        }
        transportTasks.append(lostTask)
    }

    /// Gate disabled: pause transport consumption; keep the single consumer and event stream, and resume after reactivation.
    public func deactivate() async -> [UserInputID] {
        isActive = false
        lifecycleGeneration &+= 1
        while inFlightHandlers > 0 {
            await Task.yield()
        }
        return await routeRuntime.deactivate()
    }

    /// Process exit path: end the diagnostic rejected-frame stream.
    public func shutdown() async {
        isStopped = true
        _ = await deactivate()
        let tasks = transportTasks
        transportTasks.removeAll()
        for task in tasks { task.cancel() }
        for task in tasks { await task.value }
        modeTask?.cancel()
        await modeTask?.value
        modeTask = nil
        rejectionContinuation.finish()
        yieldContinuation.finish()
    }

    // MARK: - Transport frame handling

    private func ingestTransportFrame(
        _ frame: HookIngestFrame,
        on connectionID: HookTransportConnectionID,
        generation: UInt64
    ) async {
        guard isCurrent(generation) else { return }
        inFlightHandlers += 1
        defer { inFlightHandlers -= 1 }
        // Sender-process calibration corpus (design/reduction.md "Sender process ancestor chain"):
        // one line per frame (provider / frameID / chain), where the chain is walked from the
        // kernel by the transport when the connection is established. The logging implementation is injected in Composition (the Application layer does not depend on logging facilities).
        if let ancestry = frame.emitterAncestry {
            ancestryLog?(frame.provider, String(frame.frameID.prefix(8)), ancestry)
        }
        guard let lane = lanes[frame.provider] else {
            rejectionContinuation.yield(
                HookAdapterRejection(
                    frameID: frame.frameID,
                    reason: "missing hook lane configuration for provider"
                )
            )
            if frame.deliveryMode == .blocking {
                await routeRuntime.abandonConnection(on: connectionID)
            }
            return
        }
        switch adapt(frame, adapter: lane.adapter) {
        case .success(let adapted):
            var observations = adapted
            var yieldedEvent: HookLaneYieldEvent?
            if lane.policy.canYieldApprovals {
                let snapshot = await coordinator?.latestSnapshot()
                let downgrade = Self.filteringYieldedApprovals(
                    observations, snapshot: snapshot, policy: lane.policy
                )
                observations = downgrade.observations
                if let downgradedSession = downgrade.sessionID, !downgrade.requestKeys.isEmpty {
                    yieldedEvent = HookLaneYieldEvent(
                        sessionID: downgradedSession,
                        requestKeys: downgrade.requestKeys,
                        surface: downgrade.surface
                    )
                }
            }
            if lane.pairingMechanisms.contains(.toolPermission) {
                observations = permissionBinder.apply(observations)
            }
            if var pairer = elicitationPairers[frame.provider] {
                observations = pairer.apply(observations, frameID: frame.frameID)
                elicitationPairers[frame.provider] = pairer
            }
            // Add the executor (the direct parent of the relay in the ancestor chain = the agent process that invoked this frame);
            // placed after all transforms (yield filter / binding / pairing), and the products carry it one by one.
            // Frames without that record are skipped.
            if let executor = frame.emitterAncestry.flatMap(AncestryExecutor.resolve) {
                observations = observations.map { $0.withExecutor(executor) }
            }
            let writeBackIDs = Self.writeBackInputIDs(in: observations)
            if !writeBackIDs.isEmpty {
                let registered = await routeRuntime.registerBatch(writeBackIDs, on: connectionID)
                guard registered else {
                    rejectionContinuation.yield(
                        HookAdapterRejection(
                            frameID: frame.frameID,
                            reason: "route conflict: writeBack request already bound to a live connection"
                        )
                    )
                    // The connection holding the route answers the request. This frame is a duplicate:
                    // releasing it prevents a second relay from waiting until the provider's hook timeout.
                    if frame.deliveryMode == .blocking {
                        await routeRuntime.abandonConnection(on: connectionID)
                    }
                    return
                }
            }
            guard isCurrent(generation) else { return }
            await coordinator?.ingest(observations)
            // Yielded approvals register no route; the blocking frame is released with
            // empty stdout. A blocking frame without any route gets the same release.
            if frame.deliveryMode == .blocking, writeBackIDs.isEmpty {
                await routeRuntime.abandonConnection(on: connectionID)
                if let yieldedEvent { yieldContinuation.yield(yieldedEvent) }
            }
            await releaseAutoReviewedHooks()
        case .failure(let rejection):
            rejectionContinuation.yield(rejection)
            if frame.deliveryMode == .blocking {
                await routeRuntime.abandonConnection(on: connectionID)
            }
        }
    }

    private func handleConnectionLost(
        _ connectionID: HookTransportConnectionID,
        generation: UInt64
    ) async {
        guard isCurrent(generation) else { return }
        inFlightHandlers += 1
        defer { inFlightHandlers -= 1 }
        let removed = await routeRuntime.removeRoutes(on: connectionID)
        guard !removed.isEmpty else { return }
        // Reported whatever becomes of the lane: deactivate() waits for this handler and reports only the routes still registered when it
        // runs, so a handler that stopped here would leave the card with a request that can no longer be answered.
        let detectedAt = Date()
        for inputID in removed {
            await coordinator?.ingest(
                ResponseRouteUnavailable(
                    sessionID: inputID.sessionID,
                    inputID: inputID,
                    detectedAt: detectedAt
                )
            )
        }
    }

    private func isCurrent(_ generation: UInt64) -> Bool {
        isActive && !isStopped && lifecycleGeneration == generation
    }

    private func currentGeneration() -> UInt64? {
        guard isActive, !isStopped else { return nil }
        return lifecycleGeneration
    }

    // MARK: - Adapter dispatch + Permission bind

    /// Decode first; yield filtering must precede Permission-to-Tool binding.
    private func adapt(
        _ frame: HookIngestFrame,
        adapter: any HookObservationAdapter.Type
    ) -> Result<[AgentObservation], HookAdapterRejection> {
        let adapted = adapter.observations(
            frameID: frame.frameID,
            payload: frame.payload,
            context: frame.context,
            deliveryMode: frame.deliveryMode,
            observedAt: frame.observedAt
        )
        return adapted
    }

    /// Extract, from a frame's observations, the identities of `.writeBack` userInput requests that need route registration.
    /// coordinate = the four components of UserInputID, consistent with the rules by which the reducer constructs UserInputID
    /// (TurnID(sessionID, turnKey) + kind + requestKey).
    private static func writeBackInputIDs(in observations: [AgentObservation]) -> [UserInputID] {
        var ids: [UserInputID] = []
        for observation in observations {
            guard case .activity(let turnKey, .userInput(let uiObs)) = observation.payload else {
                continue
            }
            guard case .requested(let requestObs) = uiObs.update else { continue }
            let capability: UserInputResponseCapability
            switch requestObs {
            case .approval(let approvalObs):
                capability = approvalObs.responseCapability
            case .question(let questionObs):
                capability = questionObs.responseCapability
            case .planApproval(let planObs):
                capability = planObs.responseCapability
            case .userAction(let actionObs):
                // The hook lane produces no userAction, and capability is never writeBack —
                // the guard below is necessarily skipped; the branch exists only to close exhaustiveness.
                capability = actionObs.responseCapability
            }
            guard capability == .writeBack else { continue }
            let turnID = TurnID(sessionID: observation.sessionID, turnKey: turnKey)
            ids.append(UserInputID(turnID: turnID, kind: uiObs.kind, requestKey: uiObs.requestKey))
        }
        return ids
    }

    /// Filter before binding/publishing so a yielded approval cannot flash a hook card.
    /// Yield follows the lane policy: surface rules declared per provider; a missing
    /// presence counts as `.unknown` (GUI-biased default, covering the
    /// pre-registration race window).
    private static func filteringYieldedApprovals(
        _ observations: [AgentObservation],
        snapshot: AgentMonitorSnapshot?,
        policy: HookLanePolicy
    ) -> (observations: [AgentObservation], sessionID: SessionID?, requestKeys: [String], surface: SessionSurface) {
        var rewritten: [AgentObservation] = []
        rewritten.reserveCapacity(observations.count)
        var sessionID: SessionID?
        var surface = SessionSurface.unknown
        var requestKeys: [String] = []
        for observation in observations {
            let presence = snapshot?.presences[observation.sessionID]
            guard
                case .activity(_, .userInput(let uiObs)) = observation.payload,
                case .requested(.approval) = uiObs.update,
                policy.yieldsApproval(
                    surface: presence?.surface ?? .unknown,
                    autoDecided: presence?.approvalsAutoDecided == true
                )
            else {
                rewritten.append(observation)
                continue
            }
            if sessionID == nil {
                sessionID = observation.sessionID
                surface = presence?.surface ?? .unknown
            }
            requestKeys.append(uiObs.requestKey)
        }
        return (rewritten, sessionID, requestKeys, surface)
    }

    private func releaseAutoReviewedHooks() async {
        guard isActive, !isStopped, let snapshot = await coordinator?.latestSnapshot() else { return }
        for presence in snapshot.presences.values {
            guard presence.approvalsAutoDecided,
                  let lane = lanes[presence.id.product],
                  lane.policy.yieldsApproval(surface: presence.surface, autoDecided: true)
            else { continue }
            let removed = await routeRuntime.yieldHookApprovals(sessionID: presence.id)
            guard !removed.isEmpty else { continue }
            let now = Date()
            await coordinator?.ingest(removed.map { id in
                AgentObservation(
                    sessionID: id.sessionID, occurredAt: now, observedAt: now, evidence: .directEvent,
                    payload: .activity(turnKey: id.turnID.turnKey, observation: .userInput(
                        UserInputActivityObservation(requestKey: id.requestKey, kind: .approval,
                            update: .resolved(.resolvedAtSource))
                    ))
                )
            })
            yieldContinuation.yield(HookLaneYieldEvent(
                sessionID: presence.id,
                requestKeys: removed.map(\.requestKey),
                surface: presence.surface
            ))
        }
    }
}
