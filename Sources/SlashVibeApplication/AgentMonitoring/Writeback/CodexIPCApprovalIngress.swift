import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Native pending requests own desktop approval cards, independently of questions and hooks.
public actor CodexIPCApprovalIngress {
    private let port: any CodexIPCApprovalPort
    private let routeRuntime: AgentWritebackCoordinator
    private weak var coordinator: AgentMonitorCoordinator?
    private var tasks: [Task<Void, Never>] = []
    private var active = false
    private var isStopped = false
    private var generation = 0
    private var operations = 0
    private var followed: Set<String> = []
    private var native: [String: [CodexIPCPendingApproval]] = [:]
    private var nativeElicitations: [String: [CodexIPCPendingElicitation]] = [:]
    private var known: [String: Set<UserInputID>] = [:]
    private var published: [UserInputID: ApprovalRequestObservation] = [:]
    private var publishedUserActions: [UserInputID: UserActionRequestObservation] = [:]
    private enum Event {
        case presence(AgentMonitorSnapshot)
        case native(CodexIPCApprovalEvent)
    }
    private var queued: [Event] = []
    private var processing = false

    public init(port: any CodexIPCApprovalPort, routeRuntime: AgentWritebackCoordinator) {
        self.port = port
        self.routeRuntime = routeRuntime
    }

    public func attach(_ coordinator: AgentMonitorCoordinator) {
        self.coordinator = coordinator
    }

    public func activate() async {
        if isStopped {
            preconditionFailure("activate() after shutdown(): approval ingress has terminated and cannot be revived")
        }
        active = true
        generation += 1
        if tasks.isEmpty {
            tasks.append(Task { [weak self, weak coordinator] in
                guard let coordinator else { return }
                for await snapshot in await coordinator.makeSnapshotStream() {
                    await self?.enqueue(.presence(snapshot))
                }
            })
            tasks.append(Task { [weak self, port] in
                for await event in port.approvalEvents {
                    await self?.enqueue(.native(event))
                }
            })
        }
        if let snapshot = await coordinator?.latestSnapshot() { await enqueue(.presence(snapshot)) }
    }

    public func deactivate() async {
        active = false
        generation += 1
        queued.removeAll()
        while operations > 0 { await Task.yield() }
        let old = followed
        followed.removeAll()
        native.removeAll()
        nativeElicitations.removeAll()
        published.removeAll()
        publishedUserActions.removeAll()
        for id in old {
            let removed = await routeRuntime.removeApprovalRoutes(conversationID: id)
            await coordinator?.invalidateRoutes(removed)
            await port.unfollowApprovals(conversationID: id)
        }
    }

    /// Exit path: terminal state; calling activate() afterwards to revive crashes directly.
    public func shutdown() async {
        isStopped = true
        await deactivate()
        let old = tasks
        tasks.removeAll()
        for task in old { task.cancel() }
        for task in old { await task.value }
    }

    private func enqueue(_ event: Event) async {
        guard active else { return }
        queued.append(event)
        guard !processing else { return }
        processing = true
        defer { processing = false }
        while active, !queued.isEmpty {
            let next = queued.removeFirst()
            switch next {
            case .presence(let snapshot): await process(snapshot)
            case .native(let event): await process(event)
            }
        }
    }

    private func process(_ snapshot: AgentMonitorSnapshot) async {
        guard active else { return }
        operations += 1
        defer { operations -= 1 }
        let epoch = generation
        let desired = Set(snapshot.presences.values.compactMap { presence -> String? in
            guard presence.id.product == .codex,
                  presence.turns.values.contains(where: { !$0.state.isTerminal }) else { return nil }
            return presence.id.productSessionID
        })
        let removed = followed.subtracting(desired)
        let added = desired.subtracting(followed)
        followed = desired
        for id in removed {
            native.removeValue(forKey: id)
            nativeElicitations.removeValue(forKey: id)
            if let inputs = known.removeValue(forKey: id) {
                for input in inputs {
                    published.removeValue(forKey: input)
                    publishedUserActions.removeValue(forKey: input)
                }
                await routeRuntime.drain(requestIDs: inputs)
            }
            await port.unfollowApprovals(conversationID: id)
        }
        guard active, epoch == generation else { return }
        for id in added { await port.followApprovals(conversationID: id) }
        for id in desired {
            guard active, epoch == generation else { return }
            await reconcile(id, snapshot: snapshot, epoch: epoch)
        }
    }

    private func process(_ event: CodexIPCApprovalEvent) async {
        guard active else { return }
        operations += 1
        defer { operations -= 1 }
        let epoch = generation
        switch event {
        case .invalidated(let id):
            guard followed.contains(id) else { return }
            native.removeValue(forKey: id)
            nativeElicitations.removeValue(forKey: id)
            for input in known[id] ?? [] {
                published.removeValue(forKey: input)
                publishedUserActions.removeValue(forKey: input)
            }
            let removed = await routeRuntime.removeApprovalRoutes(conversationID: id)
            await coordinator?.invalidateRoutes(removed)
        case .synchronized(let id, let requests, let elicitations):
            guard followed.contains(id) else { return }
            native[id] = requests
            nativeElicitations[id] = elicitations
            guard let snapshot = await coordinator?.latestSnapshot(), active, epoch == generation else { return }
            await reconcile(id, snapshot: snapshot, epoch: epoch)
        }
    }

    private func reconcile(_ id: String, snapshot: AgentMonitorSnapshot, epoch: Int) async {
        guard let requests = native[id], let elicitations = nativeElicitations[id], followed.contains(id) else { return }
        let sessionID = SessionID(product: .codex, productSessionID: id)
        guard let presence = snapshot.presences[sessionID] else { return }
        var current: Set<UserInputID> = []
        var batch: [AgentObservation] = []
        var unavailable: [UserInputID] = []
        let now = Date()
        for request in requests {
            let turnID = TurnID(sessionID: sessionID, turnKey: request.turnKey)
            let inputID = UserInputID(turnID: turnID, kind: .approval, requestKey: request.route.requestKey)
            current.insert(inputID)
            guard let turn = presence.turns[turnID], !turn.state.isTerminal else { continue }
            if case .userInput(let existing)? = turn.activityLog.activities.first(where: { $0.id == inputID.activityID }), !existing.isPending { continue }
            var capability = request.responseCapability
            if capability == .writeBack,
               !(await routeRuntime.registerApprovalRoute(for: inputID, route: request.route)) {
                capability = .sourceOnly
            }
            guard active, epoch == generation else { return }
            let observation = ApprovalRequestObservation(
                toolActivityKey: request.toolActivityKey, responseCapability: capability,
                prompt: request.prompt, requestKey: inputID.requestKey, resolutionAuthority: .source
            )
            guard published[inputID] != observation else { continue }
            published[inputID] = observation
            if capability == .sourceOnly { unavailable.append(inputID) }
            batch.append(Self.observation(inputID, kind: .approval, at: now, update: .requested(.approval(observation))))
        }
        for request in elicitations {
            let turnID = TurnID(sessionID: sessionID, turnKey: request.turnKey)
            let kind: UserInputKind
            switch request.content {
            case .mcpToolApproval: kind = .approval
            case .userAction: kind = .userAction
            }
            let inputID = UserInputID(turnID: turnID, kind: kind, requestKey: request.route.requestKey)
            current.insert(inputID)
            guard let turn = presence.turns[turnID], !turn.state.isTerminal else { continue }
            if case .userInput(let existing)? = turn.activityLog.activities.first(where: { $0.id == inputID.activityID }), !existing.isPending { continue }
            guard active, epoch == generation else { return }
            // The capability is decided by the content family (approval = writeBack, userAction = dismissOnly),
            // and route registration failure downgrades to sourceOnly — the same structure as the native command approval.
            let registered = await routeRuntime.registerApprovalRoute(for: inputID, route: request.route)
            guard active, epoch == generation else { return }
            switch request.content {
            case .mcpToolApproval(let prompt, let availablePersistence):
                let capability: UserInputResponseCapability = registered ? .writeBack : .sourceOnly
                let observation = ApprovalRequestObservation(
                    toolActivityKey: inputID.requestKey, responseCapability: capability,
                    prompt: prompt, requestKey: inputID.requestKey,
                    resolutionAuthority: .source, availablePersistence: availablePersistence
                )
                guard published[inputID] != observation else { continue }
                published[inputID] = observation
                if capability == .sourceOnly { unavailable.append(inputID) }
                batch.append(Self.observation(inputID, kind: .approval, at: now, update: .requested(.approval(observation))))
            case .userAction(let prompt):
                let capability: UserInputResponseCapability = registered ? .dismissOnly : .sourceOnly
                let observation = UserActionRequestObservation(
                    elicitationKey: inputID.requestKey, server: request.serverName,
                    responseCapability: capability, prompt: prompt
                )
                guard publishedUserActions[inputID] != observation else { continue }
                publishedUserActions[inputID] = observation
                if capability == .sourceOnly { unavailable.append(inputID) }
                batch.append(Self.observation(inputID, kind: .userAction, at: now, update: .requested(.userAction(observation))))
            }
        }
        for removed in (known[id] ?? []).subtracting(current) {
            published.removeValue(forKey: removed)
            publishedUserActions.removeValue(forKey: removed)
            batch.append(Self.observation(removed, kind: removed.kind, at: now, update: .resolved(.resolvedAtSource)))
        }
        known[id] = current
        guard active, epoch == generation else { return }
        if !batch.isEmpty || !unavailable.isEmpty {
            await coordinator?.ingest(batch, invalidatingRoutes: unavailable)
        }
    }

    private static func observation(
        _ id: UserInputID, kind: UserInputKind, at date: Date, update: UserInputActivityUpdate
    ) -> AgentObservation {
        AgentObservation(
            sessionID: id.sessionID, occurredAt: date, observedAt: date, evidence: .directEvent,
            payload: .activity(turnKey: id.turnID.turnKey, observation: .userInput(
                UserInputActivityObservation(requestKey: id.requestKey, kind: kind, update: update)
            ))
        )
    }
}
