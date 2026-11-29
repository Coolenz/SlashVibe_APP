import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Writeback coordinator — the coordinate→channel mapping + writeback + drain of the outbound write-back chain.
///
/// Serializes all access to the route registry in actor form: bridge ingress route registration, coordinator write-back/drain,
/// and transport-disconnect route removal all go through this actor serially, avoiding races among register→writeback→disconnect.
///
/// The two response channels share one coordinate (`UserInputID`, 1:1 lossless):
/// - **hook lane**: the handle is the `HookTransportConnectionID` of `HookTransport` — writeback writes back through
///   `transport.sendResponse(_:on:)`, and drain releases through `transport.closeConnection(_:)`.
/// - **Codex IPC lane**: the handle is `CodexIPCQuestionRoute` (conversation + JSON-RPC id +
///   optionKey→label mapping) — writeback is translated by `CodexIPCAnswerSerializer` and then written back by
///   `codexIpc.submitUserInput`, and drain unfollows when it reaches the last route of the session.
///   The registrant is the IPC lane ingress (upgrading capability after the snapshot parses successfully), not the bridge ingress.
///
/// The registry is not persisted (invariant 9); live routes are not restored after an app restart.
public actor AgentWritebackCoordinator: UserInputWritebackPort, UserInputRouteDrain {

    private enum Route: Equatable {
        case hook(HookTransportConnectionID)
        case codexIpc(CodexIPCQuestionRoute)
        case codexSteer(CodexIPCSteerRoute)
        case codexApproval(CodexIPCApprovalRoute)
    }

    private let transport: any HookFrameSource
    private let codexIpc: any CodexIPCReplyPort
    private let codexApprovals: (any CodexIPCApprovalPort)?
    private var submitting: Set<UserInputID> = []
    private var submittedApprovals: Set<UserInputID> = []
    private var routeByInput: [UserInputID: Route] = [:]
    private var inputsByConnection: [HookTransportConnectionID: Set<UserInputID>] = [:]
    private var inputsByConversation: [String: Set<UserInputID>] = [:]

    public init(
        transport: any HookFrameSource,
        codexIpc: any CodexIPCReplyPort,
        codexApprovals: (any CodexIPCApprovalPort)? = nil
    ) {
        self.transport = transport
        self.codexIpc = codexIpc
        self.codexApprovals = codexApprovals
    }

    // MARK: - Route registration (bridge ingress on .writeBack observation; IPC lane ingress)

    /// Atomically register a batch of routes (on the same connection). Re-registering the same channel is idempotent success; if any inputID is already
    /// held by a different live channel → the whole batch fails and nothing is written (the bridge ingress rejects the whole frame on this basis).
    @discardableResult
    public func registerBatch(
        _ inputIDs: [UserInputID],
        on connectionID: HookTransportConnectionID
    ) -> Bool {
        for inputID in inputIDs {
            if let existing = routeByInput[inputID], existing != .hook(connectionID) {
                return false
            }
        }
        for inputID in inputIDs {
            routeByInput[inputID] = .hook(connectionID)
            inputsByConnection[connectionID, default: []].insert(inputID)
        }
        return true
    }

    /// IPC lane registration: bind a pending question to a Codex IPC write-back handle.
    /// Re-registering the same route is idempotent success; if the inputID is already held by a different live channel (including a hook connection) → rejected.
    @discardableResult
    public func registerIpcRoute(
        for inputID: UserInputID,
        route: CodexIPCQuestionRoute
    ) -> Bool {
        if let existing = routeByInput[inputID], existing != .codexIpc(route) {
            return false
        }
        routeByInput[inputID] = .codexIpc(route)
        inputsByConversation[route.conversationID, default: []].insert(inputID)
        return true
    }

    /// Async question (message anchor) steer route registration: handle = conversation + cwd.
    /// Re-registering the same route is idempotent success; if the inputID is already held by a different live channel → rejected.
    @discardableResult
    public func registerSteerRoute(
        for inputID: UserInputID,
        route: CodexIPCSteerRoute
    ) -> Bool {
        if let existing = routeByInput[inputID], existing != .codexSteer(route) {
            return false
        }
        routeByInput[inputID] = .codexSteer(route)
        inputsByConversation[route.conversationID, default: []].insert(inputID)
        return true
    }

    /// Remove all routes on a connection, returning the removed inputIDs (for bridge ingress to produce a route-unavailable for each).
    /// Triggered by the transport's connectionLost when a connection disappears.
    public func removeRoutes(on connectionID: HookTransportConnectionID) -> [UserInputID] {
        guard let inputIDs = inputsByConnection.removeValue(forKey: connectionID) else { return [] }
        for inputID in inputIDs {
            routeByInput.removeValue(forKey: inputID)
        }
        return Array(inputIDs)
    }

    /// IPC connection reset: revoke all IPC routes, returning the removed inputIDs
    /// (the lane ingress produces a route-unavailable for each).
    public func removeIpcRoutes() -> [UserInputID] {
        var removed: [UserInputID] = []
        for (_, inputIDs) in inputsByConversation {
            for inputID in inputIDs {
                routeByInput.removeValue(forKey: inputID)
                removed.append(inputID)
            }
        }
        inputsByConversation.removeAll()
        return removed
    }

    @discardableResult
    public func registerApprovalRoute(for inputID: UserInputID, route: CodexIPCApprovalRoute) -> Bool {
        guard codexApprovals != nil, !submittedApprovals.contains(inputID), !submitting.contains(inputID) else { return false }
        if let existing = routeByInput[inputID] {
            guard case .codexApproval(let old) = existing,
                  old.conversationID == route.conversationID, old.requestID == route.requestID,
                  old.method == route.method else { return false }
        }
        routeByInput[inputID] = .codexApproval(route)
        return true
    }

    public func removeApprovalRoutes(conversationID: String) -> [UserInputID] {
        let ids = routeByInput.compactMap { id, route -> UserInputID? in
            guard case .codexApproval(let native) = route, native.conversationID == conversationID else { return nil }
            return id
        }
        for id in ids { routeByInput.removeValue(forKey: id) }
        return ids
    }

    /// Submission wins once started; yielding only releases unsubmitted hook connections.
    public func yieldHookApprovals(sessionID: SessionID) async -> [UserInputID] {
        let connections = inputsByConnection.compactMap { connection, ids -> HookTransportConnectionID? in
            guard !ids.isEmpty, ids.allSatisfy({
                $0.sessionID == sessionID && $0.kind == .approval && !submitting.contains($0)
                    && !submittedApprovals.contains($0)
            }) else { return nil }
            return connection
        }
        var removed: [UserInputID] = []
        for connection in connections {
            // Remove all routes before the first suspension, excluding competing submits.
            removed.append(contentsOf: removeRoutes(on: connection))
        }
        for connection in connections { await transport.closeConnection(connection) }
        return removed
    }

    /// When the gate is disabled, revoke all stashed routes, so that after the underlying connection closes, reactivation does not still hold old handles.
    /// Returns the revoked inputIDs, and the upper layer downgrades the capability of pending requests back to sourceOnly;
    /// this operation does not end the port itself, and the next activation can register routes again.
    public func deactivate() async -> [UserInputID] {
        let removedInputIDs = Array(routeByInput.keys)
        let connections = Set(inputsByConnection.keys)
        let conversations = Set(inputsByConversation.keys)
        routeByInput.removeAll()
        inputsByConnection.removeAll()
        inputsByConversation.removeAll()
        for connectionID in connections {
            await transport.closeConnection(connectionID)
        }
        for conversationID in conversations {
            await codexIpc.unfollow(conversationID: conversationID)
        }
        return removedInputIDs
    }

    /// Whether a session still has a live IPC route (the lane ingress decides whether to unfollow).
    public func hasIpcRoutes(conversationID: String) -> Bool {
        !(inputsByConversation[conversationID]?.isEmpty ?? true)
    }

    /// Yield: write no response, and close the connection directly.
    /// The relay exits with empty stdout after reading EOF = no decision on the provider side, falling back to its own approval flow
    /// (Hooks > Guardian > native UI). Defensively clears the route once; idempotent, nonexistent = no-op.
    public func abandonConnection(on connectionID: HookTransportConnectionID) async {
        _ = removeRoutes(on: connectionID)
        await transport.closeConnection(connectionID)
    }

    // MARK: - Writeback (UserInputWritebackPort)

    public func submit(_ submission: ApprovalSubmission) async throws(UserInputWritebackError) {
        let id = submission.requestID
        if id.sessionID.product != .codex {
            let connectionID = try resolveHookConnection(for: id)
            guard await transport.sendResponse(WritebackSerializer.serialize(submission), on: connectionID) else {
                throw .transportFailed
            }
            return
        }
        guard !submitting.contains(id), !submittedApprovals.contains(id) else { throw .routeUnavailable }
        guard let route = routeByInput[id] else { throw .routeUnavailable }
        submitting.insert(id)
        defer { submitting.remove(id) }
        switch route {
        case .hook(let connectionID):
            let bytes = WritebackSerializer.serialize(submission)
            guard await transport.sendResponse(bytes, on: connectionID) else { throw .transportFailed }
            submittedApprovals.insert(id)
        case .codexApproval(let native):
            guard let codexApprovals else { throw .routeUnavailable }
            submittedApprovals.insert(id)
            do {
                switch native.method {
                case .command, .file:
                    try await codexApprovals.submitApproval(route: native, decision: submission.decision)
                case .elicitation:
                    // MCP tool approval goes through the elicitation response envelope; the persistence match
                    // validation was already done in the ApprovalSubmission init.
                    try await codexApprovals.submitElicitationApproval(
                        route: native, decision: submission.decision, persistence: submission.persistence
                    )
                }
            } catch {
                // Even an ambiguous timeout must never enable a second native submission.
                // The original Codex surface remains available to the user.
                throw .routeUnavailable
            }
        case .codexIpc, .codexSteer:
            throw .routeUnavailable
        }
    }

    public func submit(
        _ submission: QuestionSubmission
    ) async throws(UserInputWritebackError) -> [QuestionAnswersObservation.Answer] {
        switch routeByInput[submission.requestID] {
        case .hook(let connectionID):
            let bytes = WritebackSerializer.serialize(submission)
            guard await transport.sendResponse(bytes, on: connectionID) else {
                throw .transportFailed
            }
            return []
        case .codexIpc(let route):
            let answers = CodexIPCAnswerSerializer.translate(submission, route: route)
            do {
                try await codexIpc.submitUserInput(
                    conversationID: route.conversationID,
                    requestID: route.requestID,
                    answers: answers
                )
            } catch CodexIPCReplyError.socketUnavailable,
                    CodexIPCReplyError.connectionLost
            {
                // The channel is dead (desktop exited / connection dropped): downgrade to sourceOnly, and no longer provide a submit entry.
                throw .routeUnavailable
            } catch {
                // The connection is still alive (submission rejected / timed out): keep pending, retryable; silent + log.
                throw .transportFailed
            }
            return []
        case .codexSteer(let route):
            // The submission only carries answered questions (partial submission is valid); when the turn has ended the host rejects that
            // steer ("active turn already ended") — handle as an ordinary submission failure and keep
            // pending for the user to return to the original app. The receipt and the envelope use the same translation (same source), handed to the coordination layer
            // for optimistic bookkeeping.
            guard let envelope = CodexIPCSteerSerializer.envelopeText(submission, route: route) else {
                throw .routeUnavailable
            }
            do {
                try await codexIpc.submitSteer(
                    conversationID: route.conversationID,
                    cwd: route.cwd,
                    messageText: envelope
                )
            } catch CodexIPCReplyError.socketUnavailable,
                    CodexIPCReplyError.connectionLost
            {
                throw .routeUnavailable
            } catch {
                throw .transportFailed
            }
            return CodexIPCSteerSerializer.answeredQuestions(submission)
        case .codexApproval, nil:
            throw .routeUnavailable
        }
    }

    public func submit(_ submission: PlanApprovalSubmission) async throws(UserInputWritebackError) {
        let connectionID = try resolveHookConnection(for: submission.requestID)
        let bytes = WritebackSerializer.serialize(submission)
        guard await transport.sendResponse(bytes, on: connectionID) else {
            throw .transportFailed
        }
    }

    /// The dismiss write-back of userAction (decline/cancel) goes only through the elicitation IPC lane:
    /// the route is registered by the approval lane ingress with the `.elicitation` method. Same "one submission wins"
    /// semantics as approval submission — even a fuzzy timeout never auto-resends, and the original UI remains usable.
    public func submit(_ dismissal: UserActionDismissal) async throws(UserInputWritebackError) {
        let id = dismissal.requestID
        guard !submitting.contains(id), !submittedApprovals.contains(id) else { throw .routeUnavailable }
        guard let route = routeByInput[id], case .codexApproval(let native) = route,
              native.method == .elicitation else { throw .routeUnavailable }
        guard let codexApprovals else { throw .routeUnavailable }
        submitting.insert(id)
        defer { submitting.remove(id) }
        submittedApprovals.insert(id)
        do {
            try await codexApprovals.submitElicitationDismissal(route: native, action: dismissal.action)
        } catch {
            throw .routeUnavailable
        }
    }

    /// Resolves the legacy hook lane; native approvals use their explicit IPC route.
    private func resolveHookConnection(
        for inputID: UserInputID
    ) throws(UserInputWritebackError) -> HookTransportConnectionID {
        switch routeByInput[inputID] {
        case .hook(let connectionID):
            return connectionID
        default:
            throw .routeUnavailable
        }
    }

    // MARK: - Drain (UserInputRouteDrain)

    /// Idempotent route removal; on the hook lane close a connection when it has no live route left,
    /// on the IPC lane unfollow a session when it has no live route left. Repeated/nonexistent = success.
    public func drain(requestIDs: Set<UserInputID>) async {
        var connectionsToCheck: Set<HookTransportConnectionID> = []
        var conversationsToCheck: Set<String> = []
        for inputID in requestIDs {
            submittedApprovals.remove(inputID)
            guard let route = routeByInput.removeValue(forKey: inputID) else { continue }
            switch route {
            case .hook(let connectionID):
                if var set = inputsByConnection[connectionID] {
                    set.remove(inputID)
                    if set.isEmpty {
                        inputsByConnection.removeValue(forKey: connectionID)
                        connectionsToCheck.insert(connectionID)
                    } else {
                        inputsByConnection[connectionID] = set
                    }
                }
            case .codexIpc(let ipcRoute):
                let conversationID = ipcRoute.conversationID
                if var set = inputsByConversation[conversationID] {
                    set.remove(inputID)
                    if set.isEmpty {
                        inputsByConversation.removeValue(forKey: conversationID)
                        conversationsToCheck.insert(conversationID)
                    } else {
                        inputsByConversation[conversationID] = set
                    }
                }
            case .codexSteer(let ipcRoute):
                let conversationID = ipcRoute.conversationID
                if var set = inputsByConversation[conversationID] {
                    set.remove(inputID)
                    if set.isEmpty {
                        inputsByConversation.removeValue(forKey: conversationID)
                        conversationsToCheck.insert(conversationID)
                    } else {
                        inputsByConversation[conversationID] = set
                    }
                }
            case .codexApproval:
                // Session-level approval subscription survives individual card drains.
                break
            }
        }
        for connectionID in connectionsToCheck where inputsByConnection[connectionID] == nil {
            await transport.closeConnection(connectionID)
        }
        for conversationID in conversationsToCheck where inputsByConversation[conversationID] == nil {
            await codexIpc.unfollow(conversationID: conversationID)
        }
    }
}
