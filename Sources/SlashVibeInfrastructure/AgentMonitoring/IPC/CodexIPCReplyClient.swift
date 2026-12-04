import Darwin
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

/// Codex desktop follower shared by question writeback and native approvals.
///
/// Connects to `~/.codex/ipc/ipc.sock` (IPCRouter) of the ChatGPT.app main process; the wire format is
/// a 4-byte little-endian length prefix + JSON (`CodexIPCFrameCodec`). Lazy lifecycle:
/// Question and approval subscriptions hold independent leases. Approval recovery
/// retries follow/snapshot only; decisions are never resent after a disconnect.
///
/// Concurrency convention: the actor serializes all state. Waiters must register before sending (the actor is reentrant;
/// during the send await the peer's reply may be enqueued first), so the send action is placed in a Task spawned
/// inside the continuation closure and runs only after registration completes synchronously.
public actor CodexIPCReplyClient: CodexIPCReplyPort, CodexIPCApprovalPort {

    private let socketPath: String

    private var fd: Int32?
    private var clientId: String?
    private var followed: Set<String> = []
    private var approvalFollowed: Set<String> = []
    private var requestState = CodexIPCRequestState()
    private var approvalOwners: [String: String] = [:]
    private var pendingApprovals: [String: [CodexIPCPendingApproval]] = [:]
    private var pendingElicitations: [String: [CodexIPCPendingElicitation]] = [:]
    private var needsApprovalSnapshot: Set<String> = []
    private var approvalRecoveryTask: Task<Void, Never>?
    /// Throttle anchor for the approval-subscription recovery failure log (one per 60s, to avoid log spam from the normal idle spin when the GUI is not running).
    private var lastRecoveryFailureLogAt: Date?
    private var generation = 0
    private var readTask: Task<Void, Never>?
    private var readyTask: Task<Void, Error>?
    /// De-dup key for first-seen observation of the approval family (`conversationID#requestID`). Snapshot increments repeatedly carry the same
    /// pending request, so the log is written only at first sight; teardown clears it (id lifetime follows the connection).
    private var loggedApprovalRequests: Set<String> = []
    /// First-seen de-dup for elicitation nodes judged ignored (url / unknown mode), independent of
    /// loggedApprovalRequests (which has already consumed the raw-params log of the same key).
    private var loggedIgnoredElicitations: Set<String> = []

    private struct ResponseWaiter {
        let continuation: CheckedContinuation<InboundResponse, any Error>
        let timeout: Task<Void, Never>
    }

    private struct SnapshotWaiter {
        let key: UUID
        let continuation: CheckedContinuation<[CodexIPCPendingQuestionRequest], any Error>
        let timeout: Task<Void, Never>
    }

    private var responseWaiters: [String: ResponseWaiter] = [:]
    private var snapshotWaiters: [String: [SnapshotWaiter]] = [:]

    private struct InboundResponse: Sendable {
        let success: Bool
        let clientId: String?
    }

    private let resetContinuation: AsyncStream<Void>.Continuation
    public let connectionDidReset: AsyncStream<Void>
    public let approvalEvents: AsyncStream<CodexIPCApprovalEvent>
    private let approvalContinuation: AsyncStream<CodexIPCApprovalEvent>.Continuation
    private var isStopped = false

    // MARK: - Lifecycle

    public init(socketPath: String? = nil) {
        self.socketPath = socketPath
            ?? AgentMonitorPaths.codexIpcSocketURL().path
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        self.connectionDidReset = stream
        self.resetContinuation = continuation
        let (approvals, approvalContinuation) = AsyncStream.makeStream(of: CodexIPCApprovalEvent.self)
        self.approvalEvents = approvals
        self.approvalContinuation = approvalContinuation
    }

    deinit {
        if let fd {
            close(fd)
        }
    }

    /// Gate deactivated: disconnect and declare existing write-back handles invalid; the reset stream is kept for reuse on reactivation.
    public func deactivate() {
        approvalRecoveryTask?.cancel()
        approvalRecoveryTask = nil
        approvalFollowed.removeAll()
        teardown(notifyReset: true)
    }

    /// Exit path: disconnect and finish the reset stream. Terminal state: a write-back request arriving afterward crashes directly
    /// (otherwise a lazy reconnect would bring up a zombie connection whose event stream has already finished).
    public func shutdown() {
        isStopped = true
        deactivate()
        resetContinuation.finish()
        approvalContinuation.finish()
    }

    // MARK: - CodexIPCReplyPort

    public func pendingQuestions(
        conversationID: String
    ) async throws(CodexIPCReplyError) -> [CodexIPCPendingQuestionRequest] {
        try await ensureReady()

        followed.insert(conversationID)
        let sourceClientId = clientId ?? ""

        // Register the snapshot waiter first, then spawn the send task (the actor is reentrant; the order must not be reversed).
        return try await typed {
            try await withCheckedThrowingContinuation { continuation in
                let key = UUID()
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2.5))
                    await self?.failSnapshotWaiter(
                        conversationID: conversationID, key: key, error: .snapshotTimeout
                    )
                }
                snapshotWaiters[conversationID, default: []].append(
                    SnapshotWaiter(key: key, continuation: continuation, timeout: timeout)
                )
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.sendFrame(Self.followBroadcast(
                            conversationID: conversationID, following: true, sourceClientId: sourceClientId
                        ))
                    } catch {
                        // A send failure has already triggered the disconnect path; if the waiter was not resumed by the fallback, add one more resume.
                        await self.failSnapshotWaiter(
                            conversationID: conversationID, key: key, error: .connectionLost
                        )
                    }
                }
            }
        }
    }

    public func submitUserInput(
        conversationID: String,
        requestID: CodexIPCRequestID,
        answers: [String: [String]]
    ) async throws(CodexIPCReplyError) {
        try await ensureReady()

        guard followed.contains(conversationID) else {
            // After route registration the connection was reset / the session was drained: the handle is no longer usable.
            throw .connectionLost
        }
        let sourceClientId = clientId ?? ""
        let wireRequestID: Any
        switch requestID {
        case .int(let value): wireRequestID = value
        case .string(let value): wireRequestID = value
        }
        let answersPayload = answers.mapValues { ["answers": $0] }

        let requestId = UUID().uuidString
        guard let frame = CodexIPCFrameCodec.encode([
            "type": "request",
            "requestId": requestId,
            "sourceClientId": sourceClientId,
            "version": 1,
            "method": "thread-follower-submit-user-input",
            "params": [
                "conversationId": conversationID,
                "requestId": wireRequestID,
                "response": ["answers": answersPayload],
            ] as [String: Any],
            "timeoutMs": 8000,
        ]) else {
            // A self-built literal frame that cannot be encoded = contract violation, exposed via let-it-crash.
            preconditionFailure("CodexIpcReplyClient: invalid submit frame")
        }

        let response: InboundResponse = try await typed {
            try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(8.5))
                    await self?.failResponseWaiter(
                        requestId: requestId, error: .submitFailed
                    )
                }
                responseWaiters[requestId] = ResponseWaiter(
                    continuation: continuation, timeout: timeout
                )
                Task { [weak self, frame] in
                    guard let self else { return }
                    do {
                        try await self.sendEncoded(frame)
                    } catch {
                        await self.failResponseWaiter(requestId: requestId, error: .connectionLost)
                    }
                }
            }
        }
        guard response.success else { throw .submitFailed }
    }

    public func submitSteer(
        conversationID: String,
        cwd: String,
        messageText: String
    ) async throws(CodexIPCReplyError) {
        try await ensureReady()

        guard followed.contains(conversationID) else {
            // After route registration the connection was reset / the session was drained: the handle is no longer usable.
            throw .connectionLost
        }
        let sourceClientId = clientId ?? ""
        let requestId = UUID().uuidString
        guard let frame = CodexIPCFrameCodec.encode([
            "type": "request",
            "requestId": requestId,
            "sourceClientId": sourceClientId,
            "version": 1,
            "method": "thread-follower-steer-turn",
            "params": [
                "conversationId": conversationID,
                "input": [
                    [
                        "type": "text",
                        "text": messageText,
                        "text_elements": [String](),
                    ] as [String: Any],
                ] as [[String: Any]],
                "restoreMessage": [
                    "cwd": cwd,
                    "context": ["workspaceRoots": [cwd]],
                ] as [String: Any],
            ] as [String: Any],
            "timeoutMs": 8000,
        ]) else {
            preconditionFailure("CodexIpcReplyClient: invalid steer frame")
        }

        let response: InboundResponse = try await typed {
            try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(8.5))
                    await self?.failResponseWaiter(
                        requestId: requestId, error: .submitFailed
                    )
                }
                responseWaiters[requestId] = ResponseWaiter(
                    continuation: continuation, timeout: timeout
                )
                Task { [weak self, frame] in
                    guard let self else { return }
                    do {
                        try await self.sendEncoded(frame)
                    } catch {
                        await self.failResponseWaiter(requestId: requestId, error: .connectionLost)
                    }
                }
            }
        }
        guard response.success else { throw .submitFailed }
    }

    public func unfollow(conversationID: String) async {
        guard followed.remove(conversationID) != nil else { return }
        guard !approvalFollowed.contains(conversationID) else { return }
        requestState.remove(conversationID: conversationID)
        let sourceClientId = clientId ?? ""
        if fd != nil, clientId != nil {
            try? await sendFrame(Self.followBroadcast(
                conversationID: conversationID, following: false, sourceClientId: sourceClientId
            ))
        }
        if followed.isEmpty && approvalFollowed.isEmpty {
            teardown(notifyReset: false)
        }
    }

    // MARK: - Native approval subscription and writeback

    public func followApprovals(conversationID: String) async {
        guard approvalFollowed.insert(conversationID).inserted else { return }
        needsApprovalSnapshot.insert(conversationID)
        SlashVibeLog.log(
            "codexIpc.approvalFollow conv=\(String(conversationID.prefix(12)))",
            category: .agent,
            level: .info
        )
        startApprovalRecovery()
    }

    public func unfollowApprovals(conversationID: String) async {
        guard approvalFollowed.remove(conversationID) != nil else { return }
        needsApprovalSnapshot.remove(conversationID)
        pendingApprovals.removeValue(forKey: conversationID)
        pendingElicitations.removeValue(forKey: conversationID)
        approvalOwners.removeValue(forKey: conversationID)
        if !followed.contains(conversationID) {
            requestState.remove(conversationID: conversationID)
            if let clientId {
                try? await sendFrame(Self.followBroadcast(
                    conversationID: conversationID, following: false, sourceClientId: clientId
                ))
            }
        }
        if approvalFollowed.isEmpty {
            approvalRecoveryTask?.cancel()
            approvalRecoveryTask = nil
            if followed.isEmpty { teardown(notifyReset: false) }
        }
    }

    public func submitApproval(
        route: CodexIPCApprovalRoute, decision: ApprovalDecision
    ) async throws(CodexIPCApprovalError) {
        guard let clientId, let owner = approvalOwners[route.conversationID],
              approvalFollowed.contains(route.conversationID),
              route.epoch == "\(generation):\(owner)",
              let pending = pendingApprovals[route.conversationID]?.first(where: { $0.route == route }),
              pending.responseCapability == .writeBack else { throw .unavailable }
        let wireID: Any
        switch route.requestID {
        case .int(let value): wireID = value
        case .string(let value): wireID = value
        }
        let requestId = UUID().uuidString
        let method = route.method == .command
            ? "thread-follower-command-approval-decision" : "thread-follower-file-approval-decision"
        guard let frame = CodexIPCFrameCodec.encode([
            "type": "request", "requestId": requestId, "sourceClientId": clientId,
            "targetClientId": owner, "version": 1, "method": method, "timeoutMs": 8000,
            "params": ["conversationId": route.conversationID, "requestId": wireID,
                       "decision": decision == .approve ? "accept" : "decline"] as [String: Any],
        ]) else { preconditionFailure("invalid native approval frame") }
        do {
            let response: InboundResponse = try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(8.5))
                    await self?.failResponseWaiter(requestId: requestId, error: .submitFailed)
                }
                responseWaiters[requestId] = ResponseWaiter(continuation: continuation, timeout: timeout)
                // No suspension between validation and send: a revoked route cannot be reused.
                writeRaw(frame)
            }
            guard response.success else { throw CodexIPCApprovalError.rejected }
        } catch let error as CodexIPCApprovalError {
            throw error
        } catch {
            throw .outcomeUnknown
        }
    }

    /// MCP elicitation tool-approval write-back (codex-contracts.md "MCP elicitation"). accept's content is always an empty object (the owner
    /// does not validate the schema, and approval cards have no fields), decline is always null; persist options are session only.
    public func submitElicitationApproval(
        route: CodexIPCApprovalRoute,
        decision: ApprovalDecision,
        persistence: ApprovalPersistence?
    ) async throws(CodexIPCApprovalError) {
        guard let pending = validatedElicitationRoute(route),
              case .mcpToolApproval = pending.content else { throw .unavailable }
        let action = decision == .approve ? "accept" : "decline"
        let content: Any = decision == .approve ? [:] : NSNull()
        let meta: Any = persistence == .session
            ? ["persist": ApprovalPersistence.session.rawValue] : NSNull()
        try await submitElicitationResponse(route: route, action: action, content: content, meta: meta)
    }

    /// userAction cancel write-back (decline / cancel, content always null). An external accept for userVerification
    /// is silently dropped by the owner, but decline / cancel are empirically reachable.
    public func submitElicitationDismissal(
        route: CodexIPCApprovalRoute,
        action: UserActionDismissal.Action
    ) async throws(CodexIPCApprovalError) {
        guard let pending = validatedElicitationRoute(route),
              case .userAction = pending.content else { throw .unavailable }
        try await submitElicitationResponse(
            route: route, action: action.rawValue, content: NSNull(), meta: NSNull()
        )
    }

    /// Common validation of route validity (owner / epoch / pending hit); returns the matched entry for
    /// content-family matching (the approval family and the userAction family are mutually exclusive, to prevent misplaced submissions).
    private func validatedElicitationRoute(
        _ route: CodexIPCApprovalRoute
    ) -> CodexIPCPendingElicitation? {
        guard let owner = approvalOwners[route.conversationID],
              approvalFollowed.contains(route.conversationID),
              route.epoch == "\(generation):\(owner)",
              route.method == .elicitation,
              let pending = pendingElicitations[route.conversationID]?.first(where: { $0.route == route })
        else { return nil }
        return pending
    }

    private func submitElicitationResponse(
        route: CodexIPCApprovalRoute,
        action: String,
        content: Any,
        meta: Any
    ) async throws(CodexIPCApprovalError) {
        guard let clientId, let owner = approvalOwners[route.conversationID] else { throw .unavailable }
        let wireID: Any
        switch route.requestID {
        case .int(let value): wireID = value
        case .string(let value): wireID = value
        }
        let requestId = UUID().uuidString
        guard let frame = CodexIPCFrameCodec.encode([
            "type": "request", "requestId": requestId, "sourceClientId": clientId,
            "targetClientId": owner, "version": 1,
            "method": "thread-follower-submit-mcp-server-elicitation-response", "timeoutMs": 8000,
            "params": ["conversationId": route.conversationID, "requestId": wireID,
                       "response": ["action": action, "content": content, "_meta": meta] as [String: Any]] as [String: Any],
        ] as [String: Any]) else { preconditionFailure("invalid elicitation response frame") }
        do {
            let response: InboundResponse = try await withCheckedThrowingContinuation { continuation in
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(8.5))
                    await self?.failResponseWaiter(requestId: requestId, error: .submitFailed)
                }
                responseWaiters[requestId] = ResponseWaiter(continuation: continuation, timeout: timeout)
                // No suspension between validation and send: a revoked route cannot be reused.
                writeRaw(frame)
            }
            guard response.success else { throw CodexIPCApprovalError.rejected }
        } catch let error as CodexIPCApprovalError {
            throw error
        } catch {
            throw .outcomeUnknown
        }
    }

    private func startApprovalRecovery() {
        guard approvalRecoveryTask == nil else { return }
        approvalRecoveryTask = Task { [weak self] in
            while !Task.isCancelled {
                await self?.recoverApprovalSubscriptions()
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
            }
        }
    }

    private func recoverApprovalSubscriptions() async {
        guard !approvalFollowed.isEmpty, !needsApprovalSnapshot.isEmpty else { return }
        do {
            try await ensureReady()
            guard !Task.isCancelled, let clientId else { return }
            for id in needsApprovalSnapshot where approvalFollowed.contains(id) {
                try await sendFrame(Self.followBroadcast(
                    conversationID: id, following: true, sourceClientId: clientId
                ))
            }
        } catch {
            // No approval decisions are sent by recovery; retry only the subscription.
            // A failure must not be fully silent: when the side channel breaks, the cause must be visible on site (throttled to 60s,
            // so the normal idle spin when the GUI is not running does not spam).
            let now = Date()
            if let last = lastRecoveryFailureLogAt, now.timeIntervalSince(last) < 60 { return }
            lastRecoveryFailureLogAt = now
            SlashVibeLog.log(
                "codexIpc.approvalRecoveryFailed followed=\(approvalFollowed.count) error=\(error)",
                category: .agent,
                level: .warning
            )
        }
    }

    // MARK: - Connection setup

    private func ensureReady() async throws(CodexIPCReplyError) {
        if isStopped {
            preconditionFailure("write-back request arrived after stop(): reply client has terminated")
        }
        if fd != nil, clientId != nil { return }
        if let existing = readyTask {
            try await Self.mapReadyTaskResult(existing)
            return
        }
        let task = Task { [weak self] in
            guard let self else { return }
            try await self.connectAndInitialize()
        }
        readyTask = task
        do {
            try await Self.mapReadyTaskResult(task)
        } catch {
            readyTask = nil
            throw error
        }
        readyTask = nil
    }

    /// typed throws adaptation: `withCheckedThrowingContinuation` throws `any Error`,
    /// waiters only resume with `CodexIPCReplyError`, and here it is explicitly narrowed back to the typed error.
    /// Actor-isolated instance method: the closure is formed at the call site and runs on this actor (the registration part touches state synchronously).
    private func typed<T: Sendable>(
        _ body: () async throws -> T
    ) async throws(CodexIPCReplyError) -> T {
        do {
            return try await body()
        } catch let error as CodexIPCReplyError {
            throw error
        } catch {
            throw .connectionLost
        }
    }

    private static func mapReadyTaskResult(
        _ task: Task<Void, Error>
    ) async throws(CodexIPCReplyError) {
        do {
            try await task.value
        } catch let error as CodexIPCReplyError {
            throw error
        } catch {
            throw .handshakeFailed
        }
    }

    private func connectAndInitialize() async throws(CodexIPCReplyError) {
        do {
            try await connectAndInitializeLocked()
        } catch {
            // Any initialization failure must not leave behind a half-open fd / read loop / waiter.
            teardown(notifyReset: false)
            throw error
        }
    }

    private func connectAndInitializeLocked() async throws(CodexIPCReplyError) {
        guard let newFD = await Self.connectNonblocking(socketPath: socketPath) else {
            throw .socketUnavailable
        }
        fd = newFD
        generation += 1
        let currentGeneration = generation
        readTask = Task.detached(priority: .background) { [weak self] in
            await self?.runReadLoop(fd: newFD, generation: currentGeneration)
        }

        let response: InboundResponse = try await typed {
            try await withCheckedThrowingContinuation { continuation in
                let requestId = UUID().uuidString
                let timeout = Task { [weak self] in
                    try? await Task.sleep(for: .seconds(2))
                    await self?.failResponseWaiter(requestId: requestId, error: .handshakeFailed)
                }
                responseWaiters[requestId] = ResponseWaiter(
                    continuation: continuation, timeout: timeout
                )
                Task { [weak self] in
                    guard let self else { return }
                    do {
                        try await self.sendFrame([
                            "type": "request",
                            "requestId": requestId,
                            "method": "initialize",
                            "params": ["clientType": "slashvibe"] as [String: Any],
                        ])
                    } catch {
                        await self.failResponseWaiter(requestId: requestId, error: .handshakeFailed)
                    }
                }
            }
        }
        guard response.success, let initializedClientID = response.clientId else {
            // initialize rejected means no client identity: this connection cannot carry any further operation.
            throw .handshakeFailed
        }
        clientId = initializedClientID
        SlashVibeLog.log(
            "codexIpc.connected clientId=\(String(initializedClientID.prefix(8)))",
            category: .agent,
            level: .info
        )
    }

    /// Non-blocking connect + poll to wait for completion (3s limit), returning an fd usable for reads and writes.
    /// Returns nil when the socket is missing, has no listener, or times out (the caller maps it to `socketUnavailable`).
    private static func connectNonblocking(socketPath: String) async -> Int32? {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { return nil }
        var on: Int32 = 1
        _ = setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
        let flags = fcntl(fd, F_GETFL, 0)
        _ = fcntl(fd, F_SETFL, flags | O_NONBLOCK)

        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let capacity = MemoryLayout.size(ofValue: address.sun_path)
        guard socketPath.utf8.count < capacity else {
            close(fd)
            return nil
        }
        _ = socketPath.withCString { cString in
            strncpy(&address.sun_path.0, cString, capacity - 1)
        }
        let result = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { sockaddrPtr in
                connect(fd, sockaddrPtr, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        if result == 0 { return fd }
        guard errno == EINPROGRESS else {
            close(fd)
            return nil
        }
        var pollFD = pollfd(fd: fd, events: Int16(POLLOUT), revents: 0)
        guard poll(&pollFD, 1, 3000) > 0 else {
            close(fd)
            return nil
        }
        var soError: Int32 = 0
        var length = socklen_t(MemoryLayout<Int32>.size)
        getsockopt(fd, SOL_SOCKET, SO_ERROR, &soError, &length)
        guard soError == 0 else {
            close(fd)
            return nil
        }
        return fd
    }

    // MARK: - Read loop (off-actor)

    private nonisolated func runReadLoop(fd: Int32, generation: Int) async {
        var buffer = Data()
        var chunk = [UInt8](repeating: 0, count: 65_536)
        while !Task.isCancelled {
            let bytesRead = read(fd, &chunk, chunk.count)
            if bytesRead > 0 {
                buffer.append(contentsOf: chunk[0..<bytesRead])
                do {
                    while let payload = try CodexIPCFrameCodec.popFrame(from: &buffer) {
                        await handleInbound(payload: payload, generation: generation)
                    }
                } catch {
                    await handleDisconnect(generation: generation)
                    return
                }
                continue
            }
            if bytesRead == 0 {
                await handleDisconnect(generation: generation)
                return
            }
            if errno == EAGAIN || errno == EWOULDBLOCK {
                // A long-session snapshot can exceed 1 MiB. A fixed sleep would limit receive throughput in the small window of the Unix socket,
                // causing a valid snapshot still in transit to exceed the 2.5s deadline.
                // The read loop runs outside the actor; it wakes immediately when data arrives, and cancellation waits at most 100ms.
                var readiness = pollfd(fd: fd, events: Int16(POLLIN), revents: 0)
                if poll(&readiness, 1, 100) < 0 && errno != EINTR {
                    await handleDisconnect(generation: generation)
                    return
                }
                await Task.yield()
                continue
            }
            await handleDisconnect(generation: generation)
            return
        }
    }

    // MARK: - Inbound dispatch

    /// Retain first-seen diagnostics for supported and not-yet-supported approval families.
    private func logFirstSeenApprovalRequests(_ snapshot: CodexIPCSnapshotParser.Snapshot) {
        for approval in snapshot.pendingApprovals {
            let key = "\(snapshot.conversationID)#\(approval.requestID)"
            guard loggedApprovalRequests.insert(key).inserted else { continue }
            let params = String(decoding: approval.rawParams, as: UTF8.self)
            let clipped = params.count > 2_000 ? String(params.prefix(2_000)) + "…" : params
            SlashVibeLog.log(
                "codexIpc.approvalRequest conv=\(String(snapshot.conversationID.prefix(8))) id=\(approval.requestID) method=\(approval.method) params=\(clipped)",
                category: .agent,
                level: .info
            )
        }
    }

    private func handleInbound(payload: Data, generation: Int) {
        guard generation == self.generation else { return }
        guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any] else {
            return
        }
        switch object["type"] as? String {
        case "response":
            guard let requestId = object["requestId"] as? String else { return }
            let success = (object["resultType"] as? String) == "success"
            let resultClientID = (object["result"] as? [String: Any])?["clientId"] as? String
            resumeResponseWaiter(
                requestId: requestId,
                response: InboundResponse(success: success, clientId: resultClientID)
            )
        case "broadcast":
            handleBroadcast(object, payload: payload)
        case "client-discovery-request":
            // SV takes on no business requests; always canHandle=false (the router will find another owner itself).
            guard let requestId = object["requestId"] as? String,
                  let frame = CodexIPCFrameCodec.encode([
                      "type": "client-discovery-response",
                      "requestId": requestId,
                      "response": ["canHandle": false] as [String: Any],
                  ])
            else { return }
            writeRaw(frame)
        default:
            break
        }
    }

    private func handleBroadcast(_ object: [String: Any], payload: Data) {
        let params = object["params"] as? [String: Any] ?? [:]
        if object["method"] as? String == "client-status-changed" {
            if params["status"] as? String == "disconnected", let owner = params["clientId"] as? String {
                for (id, currentOwner) in approvalOwners where currentOwner == owner {
                    invalidateApprovals(id)
                }
            }
            return
        }
        if object["method"] as? String == "ipc-connection-reset" {
            for id in approvalFollowed { invalidateApprovals(id) }
            return
        }
        guard let id = params["conversationId"] as? String,
              followed.contains(id) || approvalFollowed.contains(id) else { return }
        if let host = params["hostId"] as? String, host != "local" { return }
        if let targets = params["targetClientIds"] as? [String], let clientId, !targets.contains(clientId) { return }
        switch requestState.consume(payload) {
        case .ignored: return
        case .needsSnapshot(let id):
            invalidateApprovals(id)
        case .synchronized(let id, let owner, let requests):
            guard let encoded = try? JSONEncoder().encode(requests),
                  let objects = try? JSONSerialization.jsonObject(with: encoded) as? [[String: Any]]
            else { invalidateApprovals(id); return }
            let snapshot = CodexIPCSnapshotParser.parse(conversationID: id, requests: objects)
            logFirstSeenApprovalRequests(snapshot)
            resumeSnapshotWaiters(conversationID: id, pending: snapshot.pendingQuestions)
            guard approvalFollowed.contains(id) else { return }
            let supportedCount = objects.filter {
                CodexIPCApprovalRoute.Method(rawValue: $0["method"] as? String ?? "") != nil
            }.count
            guard let approvals = CodexIPCApprovalParser.parse(snapshot: snapshot, epoch: "\(generation):\(owner)"),
                  let elicitations = CodexIPCElicititationParser.parse(snapshot: snapshot, epoch: "\(generation):\(owner)"),
                  approvals.count + elicitations.consumed == supportedCount
            else { invalidateApprovals(id); return }
            logIgnoredElicitations(id, ignored: elicitations.ignored)
            approvalOwners[id] = owner
            pendingApprovals[id] = approvals
            pendingElicitations[id] = elicitations.pending
            needsApprovalSnapshot.remove(id)
            approvalContinuation.yield(.synchronized(
                conversationID: id, requests: approvals, elicitations: elicitations.pending
            ))
        }
    }

    /// The first sight of an elicitation node judged ignored writes an ignore reason log (the observability surface of the families
    /// not integrated in the first version — not doing it would equal silently swallowing requests).
    private func logIgnoredElicitations(
        _ conversationID: String, ignored: [CodexIPCElicititationParser.Ignored]
    ) {
        for entry in ignored {
            let key = "\(conversationID)#\(entry.requestID)"
            guard loggedIgnoredElicitations.insert(key).inserted else { continue }
            SlashVibeLog.log(
                "codexIpc.elicitationIgnored conv=\(String(conversationID.prefix(8))) id=\(entry.requestID) reason=\(entry.reason)",
                category: .agent,
                level: .info
            )
        }
    }

    private func invalidateApprovals(_ id: String) {
        requestState.remove(conversationID: id)
        approvalOwners.removeValue(forKey: id)
        pendingApprovals.removeValue(forKey: id)
        pendingElicitations.removeValue(forKey: id)
        guard approvalFollowed.contains(id) else { return }
        needsApprovalSnapshot.insert(id)
        approvalContinuation.yield(.invalidated(conversationID: id))
    }

    private func handleDisconnect(generation: Int) {
        guard generation == self.generation else { return }
        teardown(notifyReset: true)
    }

    /// Disconnect and clean up all connection state; with `notifyReset`, declare handles invalid externally.
    private func teardown(notifyReset: Bool) {
        readyTask?.cancel()
        readyTask = nil
        if let fd {
            close(fd)
        }
        fd = nil
        clientId = nil
        readTask?.cancel()
        readTask = nil
        generation += 1
        followed.removeAll()
        loggedApprovalRequests.removeAll()
        loggedIgnoredElicitations.removeAll()
        requestState = CodexIPCRequestState()
        for id in approvalFollowed { invalidateApprovals(id) }
        approvalOwners.removeAll()
        pendingApprovals.removeAll()
        pendingElicitations.removeAll()

        for (_, waiter) in responseWaiters {
            waiter.timeout.cancel()
            waiter.continuation.resume(throwing: CodexIPCReplyError.connectionLost)
        }
        responseWaiters.removeAll()
        for (_, waiters) in snapshotWaiters {
            for waiter in waiters {
                waiter.timeout.cancel()
                waiter.continuation.resume(throwing: CodexIPCReplyError.connectionLost)
            }
        }
        snapshotWaiters.removeAll()

        if notifyReset {
            resetContinuation.yield(())
        }
    }

    // MARK: - Waiter bookkeeping

    private func failResponseWaiter(requestId: String, error: CodexIPCReplyError) {
        guard let waiter = responseWaiters.removeValue(forKey: requestId) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(throwing: error)
    }

    private func resumeResponseWaiter(requestId: String, response: InboundResponse) {
        guard let waiter = responseWaiters.removeValue(forKey: requestId) else { return }
        waiter.timeout.cancel()
        waiter.continuation.resume(returning: response)
    }

    private func failSnapshotWaiter(conversationID: String, key: UUID, error: CodexIPCReplyError) {
        guard var waiters = snapshotWaiters[conversationID],
              let index = waiters.firstIndex(where: { $0.key == key })
        else { return }
        let waiter = waiters.remove(at: index)
        snapshotWaiters[conversationID] = waiters.isEmpty ? nil : waiters
        waiter.timeout.cancel()
        waiter.continuation.resume(throwing: error)
    }

    private func resumeSnapshotWaiters(
        conversationID: String,
        pending: [CodexIPCPendingQuestionRequest]
    ) {
        guard let waiters = snapshotWaiters.removeValue(forKey: conversationID) else { return }
        for waiter in waiters {
            waiter.timeout.cancel()
            waiter.continuation.resume(returning: pending)
        }
    }

    // MARK: - Outbound

    private static func followBroadcast(
        conversationID: String,
        following: Bool,
        sourceClientId: String
    ) -> [String: Any] {
        [
            "type": "broadcast",
            "method": "thread-stream-following-changed",
            "sourceClientId": sourceClientId,
            "params": [
                "conversationId": conversationID,
                "hostId": "local",
                "following": following,
            ] as [String: Any],
            "version": 1,
        ]
    }

    private func sendFrame(_ object: [String: Any]) async throws(CodexIPCReplyError) {
        guard let frame = CodexIPCFrameCodec.encode(object) else {
            throw .connectionLost
        }
        try await sendEncoded(frame)
    }

    /// Write out an already encoded frame. Task capture only allows Sendable (Data); large outbound frames do not exist.
    private func sendEncoded(_ frame: Data) async throws(CodexIPCReplyError) {
        guard let fd else {
            throw .connectionLost
        }
        guard writeAll(fd, frame) else {
            handleDisconnect(generation: generation)
            throw .connectionLost
        }
    }

    /// Full write of small frames (follow/submit are both < 4KB). A partial-write loop on a non-blocking fd;
    /// if 2s passes without finishing the write, it is judged dead. Snapshots go only inbound; large outbound frames do not exist.
    private func writeAll(_ fd: Int32, _ data: Data) -> Bool {
        let deadline = Date().addingTimeInterval(2)
        var offset = 0
        return data.withUnsafeBytes { (rawBuffer: UnsafeRawBufferPointer) -> Bool in
            guard let base = rawBuffer.baseAddress else { return false }
            while offset < data.count {
                let written = write(fd, base + offset, data.count - offset)
                if written > 0 {
                    offset += written
                    continue
                }
                if written < 0, errno == EAGAIN || errno == EWOULDBLOCK {
                    if Date() > deadline { return false }
                    usleep(2_000)
                    continue
                }
                return false
            }
            return true
        }
    }

    /// Write a raw frame directly on a connected session (discovery reply); a write failure is handled as a disconnect.
    private func writeRaw(_ frame: Data) {
        guard let fd else { return }
        guard writeAll(fd, frame) else {
            handleDisconnect(generation: generation)
            return
        }
    }
}
