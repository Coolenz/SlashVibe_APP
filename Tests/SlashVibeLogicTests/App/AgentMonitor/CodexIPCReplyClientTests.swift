import Darwin
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing

/// Loopback verification of `CodexIPCReplyClient` against a real Unix socket: a fake IPCRouter (initialize →
/// follow → snapshot → submit) runs the full flow against the client. The wire shapes come from a real-device
/// capture.
@Suite struct CodexIPCReplyClientTests {

    @Test func longConversationSnapshotStillResolvesWaitingQuestions() async throws {
        let router = FakeIPCRouter(snapshotPaddingBytes: 8 * 1024 * 1024)
        try router.start()
        let client = CodexIPCReplyClient(socketPath: router.path)
        defer { Task { await client.shutdown() } }
        let pending = try await client.pendingQuestions(conversationID: "conv-1")
        #expect(pending.first?.requestID == .int(42))
        #expect(pending.first?.questions.count == 2)
    }

    @Test(arguments: [CodexIPCApprovalRoute.Method.command, .file])
    func nativeApprovalUsesOwnerTypedIDAndKeepsIndependentSubscription(method: CodexIPCApprovalRoute.Method) async throws {
        let router = FakeIPCRouter(includeApprovals: true)
        try router.start()
        let client = CodexIPCReplyClient(socketPath: router.path)
        let events = NativeEventCollector()
        let task = Task {
            for await event in await client.approvalEvents { await events.append(event) }
        }
        await client.followApprovals(conversationID: "conv-1")
        _ = try await client.pendingQuestions(conversationID: "conv-1")
        try await waitForEvents(events) { $0.contains { if case .synchronized(_, let requests, _) = $0 { return requests.count == 2 }; return false } }
        await client.unfollow(conversationID: "conv-1")
        #expect(!router.receivedFrames.contains { ($0["params"] as? [String: Any])?["following"] as? Bool == false })
        let requests = await events.latestRequests()
        let pending = try #require(requests.first { $0.route.method == method })
        try await client.submitApproval(route: pending.route, decision: .approve)
        try await waitForEvents(events) { $0.contains { if case .synchronized(_, let requests, _) = $0 { return requests.count == 1 }; return false } }
        let frame = try #require(router.receivedFrames.first {
            ($0["method"] as? String)?.contains("approval-decision") == true
        })
        #expect(frame["targetClientId"] as? String == "desktop-owner")
        let params = try #require(frame["params"] as? [String: Any])
        #expect(params["decision"] as? String == "accept")
        if method == .command {
            #expect(params["requestId"] as? Int == 51)
        } else {
            #expect(params["requestId"] as? String == "file-51")
        }
        await #expect(throws: CodexIPCApprovalError.unavailable) {
            try await client.submitApproval(route: pending.route, decision: .deny)
        }
        await client.unfollowApprovals(conversationID: "conv-1")
        await client.shutdown()
        await task.value
    }

    @Test func pendingQuestionsAndSubmitRoundTripOnLiveSocket() async throws {
        let router = FakeIPCRouter()
        try router.start()

        let client = CodexIPCReplyClient(socketPath: router.path)
        defer { Task { await client.shutdown() } }

        let pending = try await client.pendingQuestions(conversationID: "conv-1")
        #expect(pending.count == 1)
        let request = try #require(pending.first)
        #expect(request.conversationID == "conv-1")
        #expect(request.requestID == .int(42))
        #expect(request.questions.map(\.id) == ["framework", "editor"])
        #expect(request.questions.first?.optionLabels == ["SwiftPM (Recommended)", "Xcode project"])

        try await client.submitUserInput(
            conversationID: "conv-1",
            requestID: .int(42),
            answers: ["framework": ["SwiftPM (Recommended)"], "editor": ["VS Code"]]
        )

        // Write-back frame received by the fake router: requestId must stay a JSON integer (a string would be silently dropped).
        let frames = router.receivedFrames
        let follow = try #require(frames.first {
            $0["method"] as? String == "thread-stream-following-changed"
        })
        #expect((follow["params"] as? [String: Any])?["conversationId"] as? String == "conv-1")
        #expect((follow["params"] as? [String: Any])?["following"] as? Bool == true)

        let submit = try #require(frames.first {
            $0["method"] as? String == "thread-follower-submit-user-input"
        })
        #expect(submit["requestId"] as? Int == nil)  // our own envelope's requestId is a UUID
        let params = try #require(submit["params"] as? [String: Any])
        #expect(params["requestId"] as? Int == 42)
        let response = try #require(params["response"] as? [String: Any])
        let answers = try #require(response["answers"] as? [String: [String: Any]])
        #expect(answers["framework"]?["answers"] as? [String] == ["SwiftPM (Recommended)"])
        #expect(answers["editor"]?["answers"] as? [String] == ["VS Code"])
    }

    @Test func unfollowEmitsBroadcastAndClosesWhenLast() async throws {
        let router = FakeIPCRouter()
        try router.start()

        let client = CodexIPCReplyClient(socketPath: router.path)
        _ = try await client.pendingQuestions(conversationID: "conv-1")
        await client.unfollow(conversationID: "conv-1")

        try await waitForRouter(router) { frames in
            frames.contains {
                $0["method"] as? String == "thread-stream-following-changed"
                    && ($0["params"] as? [String: Any])?["following"] as? Bool == false
            }
        }
    }

    @Test func submitWithoutFollowThrowsConnectionLost() async throws {
        let router = FakeIPCRouter()
        try router.start()

        let client = CodexIPCReplyClient(socketPath: router.path)
        // Only complete connect + initialize (after one pendingQuestions, unfollow tears down the connection,
        // so submit directly against the un-followed session here).
        await #expect(throws: CodexIPCReplyError.connectionLost) {
            try await client.submitUserInput(
                conversationID: "conv-unknown",
                requestID: .int(1),
                answers: ["q": ["a"]]
            )
        }
    }

    @Test func missingSocketThrowsUnavailable() async {
        let client = CodexIPCReplyClient(
            socketPath: "/tmp/slashvibe-tests/no-such-\(UUID().uuidString).sock"
        )
        await #expect(throws: CodexIPCReplyError.socketUnavailable) {
            _ = try await client.pendingQuestions(conversationID: "conv-1")
        }
    }

    // MARK: - Helpers

    private func waitForRouter(
        _ router: FakeIPCRouter,
        timeout: TimeInterval = 3,
        _ predicate: @Sendable ([[String: Any]]) -> Bool
    ) async throws {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if predicate(router.receivedFrames) { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TimeoutError()
    }

    private struct TimeoutError: Error {}

    private func waitForEvents(_ events: NativeEventCollector, _ predicate: ([CodexIPCApprovalEvent]) -> Bool) async throws {
        let until = Date().addingTimeInterval(3)
        while Date() < until {
            if predicate(await events.all) { return }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw TimeoutError()
    }
}

actor NativeEventCollector {
    var all: [CodexIPCApprovalEvent] = []
    func append(_ event: CodexIPCApprovalEvent) { all.append(event) }
    func latestRequests() -> [CodexIPCPendingApproval] {
        for event in all.reversed() {
            if case .synchronized(_, let requests, _) = event { return requests }
        }
        return []
    }
}

/// Fake IPCRouter: a single-connection scripted service.
/// initialize → success + clientId; follow(true) → pushes a snapshot containing a pending question;
/// submit → success. All inbound frames are recorded.
private final class FakeIPCRouter: @unchecked Sendable {

    let path: String
    private let lock = NSLock()
    private var frames: [[String: Any]] = []
    private var task: Task<Void, Never>?
    private let includeApprovals: Bool
    private let snapshotPaddingBytes: Int

    init(includeApprovals: Bool = false, snapshotPaddingBytes: Int = 0) {
        self.includeApprovals = includeApprovals
        self.snapshotPaddingBytes = snapshotPaddingBytes
        // sockaddr_un.sun_path limit is 104 bytes: temporaryDirectory prefix + UUID would be too long
        // (when too long, bind silently truncates the path while the client-side length guard rejects it outright),
        // so a short path must be used.
        self.path = "/tmp/svip-ipc-\(UUID().uuidString.prefix(8)).sock"
    }

    var receivedFrames: [[String: Any]] {
        lock.lock()
        defer { lock.unlock() }
        return frames
    }

    func start() throws {
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw StartError.socketCreationFailed }
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        _ = path.withCString { strncpy(&address.sun_path.0, $0, MemoryLayout.size(ofValue: address.sun_path) - 1) }
        let bindResult = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) {
                bind(fd, $0, socklen_t(MemoryLayout<sockaddr_un>.size))
            }
        }
        guard bindResult == 0, listen(fd, 1) == 0 else {
            close(fd)
            throw StartError.bindFailed
        }

        task = Task.detached { [path, includeApprovals, snapshotPaddingBytes, weak self] in
            defer { unlink(path); close(fd) }
            // Single connection; exit after 5s with no inbound data, to avoid the test hanging.
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var tv = timeval(tv_sec: 5, tv_usec: 0)
            _ = setsockopt(client, SOL_SOCKET, SO_RCVTIMEO, &tv, socklen_t(MemoryLayout<timeval>.size))
            var on: Int32 = 1
            _ = setsockopt(client, SOL_SOCKET, SO_NOSIGPIPE, &on, socklen_t(MemoryLayout<Int32>.size))
            if snapshotPaddingBytes > 0 {
                var capacity: Int32 = 8192
                _ = setsockopt(client, SOL_SOCKET, SO_SNDBUF, &capacity, socklen_t(MemoryLayout<Int32>.size))
            }
            defer { close(client) }

            var buffer = Data()
            var chunk = [UInt8](repeating: 0, count: 16_384)
            loop: while true {
                let bytesRead = read(client, &chunk, chunk.count)
                if bytesRead <= 0 { break }
                buffer.append(contentsOf: chunk[0..<bytesRead])
                while let payload = try? CodexIPCFrameCodec.popFrame(from: &buffer) {
                    guard let object = try? JSONSerialization.jsonObject(with: payload) as? [String: Any]
                    else { continue }
                    self?.record(object)
                    for var reply in Self.replies(to: object, includeApprovals: includeApprovals) {
                        if snapshotPaddingBytes > 0,
                           var params = reply["params"] as? [String: Any],
                           var change = params["change"] as? [String: Any],
                           var state = change["conversationState"] as? [String: Any] {
                            state["historyPadding"] = String(repeating: "x", count: snapshotPaddingBytes)
                            change["conversationState"] = state
                            params["change"] = change
                            reply["params"] = params
                        }
                        if let frame = CodexIPCFrameCodec.encode(reply) {
                            _ = frame.withUnsafeBytes { raw in
                                var offset = 0
                                while offset < raw.count {
                                    let sent = write(client, raw.baseAddress! + offset, raw.count - offset)
                                    if sent <= 0 { return }
                                    offset += sent
                                }
                            }
                        }
                    }
                    if Self.shouldClose(after: object) { break loop }
                }
            }
        }
    }

    private func record(_ frame: [String: Any]) {
        lock.lock()
        defer { lock.unlock() }
        frames.append(frame)
    }

    private enum StartError: Error {
        case socketCreationFailed, bindFailed
    }

    /// Reply script for each inbound frame.
    private static func replies(to frame: [String: Any], includeApprovals: Bool) -> [[String: Any]] {
        guard let type = frame["type"] as? String else { return [] }
        switch type {
        case "request":
            let method = frame["method"] as? String
            let requestId = frame["requestId"] as? String ?? ""
            if method == "initialize" {
                return [[
                    "type": "response",
                    "requestId": requestId,
                    "method": "initialize",
                    "resultType": "success",
                    "result": ["clientId": "fake-router-client"] as [String: Any],
                ] as [String: Any]]
            }
            if method == "thread-follower-submit-user-input" {
                return [[
                    "type": "response",
                    "requestId": requestId,
                    "resultType": "success",
                    "result": ["ok": true] as [String: Any],
                ] as [String: Any]]
            }
            if method == "thread-follower-command-approval-decision" || method == "thread-follower-file-approval-decision" {
                return [
                    ["type": "response", "requestId": requestId, "resultType": "success", "result": ["ok": true]],
                    ["type": "broadcast", "method": "thread-stream-state-changed", "sourceClientId": "desktop-owner",
                     "params": ["conversationId": "conv-1", "change": ["type": "patches", "baseRevision": 3, "revision": 4,
                         "patches": [["op": "remove", "path": ["requests", method == "thread-follower-command-approval-decision" ? 1 : 2] as [Any]]]] as [String: Any]]]
                ]
            }
            return []
        case "broadcast":
            let method = frame["method"] as? String
            let params = frame["params"] as? [String: Any] ?? [:]
            if method == "thread-stream-following-changed",
               params["following"] as? Bool == true,
               let conversationID = params["conversationId"] as? String
            {
                return [snapshotFrame(conversationID: conversationID, includeApprovals: includeApprovals)]
            }
            return []
        default:
            return []
        }
    }

    /// After follow(false) the connection is closed by the client; here it is enough to end the read loop after receiving unfollow.
    private static func shouldClose(after frame: [String: Any]) -> Bool {
        guard frame["type"] as? String == "broadcast",
              frame["method"] as? String == "thread-stream-following-changed",
              let params = frame["params"] as? [String: Any],
              params["following"] as? Bool == false
        else { return false }
        return true
    }

    /// A state-changed snapshot frame containing two pending questions (requestId = integer 42).
    private static func snapshotFrame(conversationID: String, includeApprovals: Bool) -> [String: Any] {
        var frame: [String: Any] = [
            "type": "broadcast",
            "method": "thread-stream-state-changed",
            "version": 11,
            "sourceClientId": "desktop-owner",
            "params": [
                "conversationId": conversationID,
                "change": [
                    "type": "snapshot",
                    "revision": 3,
                    "conversationState": [
                        "id": conversationID,
                        "hostId": "local",
                        "turns": [[String: Any]](),
                        "requests": [
                            [
                                "id": 42,
                                "method": "item/tool/requestUserInput",
                                "params": [
                                    "threadId": conversationID,
                                    "turnId": "turn-a",
                                    "itemId": "item_a",
                                    "questions": [
                                        [
                                            "id": "framework",
                                            "header": "Build",
                                            "question": "Which build system?",
                                            "isOther": false,
                                            "isSecret": false,
                                            "options": [
                                                ["label": "SwiftPM (Recommended)"],
                                                ["label": "Xcode project"],
                                            ],
                                        ] as [String: Any],
                                        [
                                            "id": "editor",
                                            "header": "Editor",
                                            "question": "Which editor?",
                                            "isOther": false,
                                            "isSecret": false,
                                            "options": [
                                                ["label": "VS Code"],
                                                ["label": "Vim"],
                                            ],
                                        ] as [String: Any],
                                    ],
                                ] as [String: Any],
                            ],
                        ],
                    ] as [String: Any],
                ] as [String: Any],
            ] as [String: Any],
        ]
        if includeApprovals {
            var params = frame["params"] as! [String: Any]
            var change = params["change"] as! [String: Any]
            var state = change["conversationState"] as! [String: Any]
            var requests = state["requests"] as! [[String: Any]]
            requests.append(["id": 51, "method": "item/commandExecution/requestApproval",
                             "params": ["threadId": conversationID, "turnId": "turn-a", "itemId": "cmd", "command": "echo hi"]])
            requests.append(["id": "file-51", "method": "item/fileChange/requestApproval",
                             "params": ["threadId": conversationID, "turnId": "turn-a", "itemId": "file", "reason": "edit"]])
            state["requests"] = requests
            change["conversationState"] = state
            params["change"] = change
            frame["params"] = params
        }
        return frame
    }
}
