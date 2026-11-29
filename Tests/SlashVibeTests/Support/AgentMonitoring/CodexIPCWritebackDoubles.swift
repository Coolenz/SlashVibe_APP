import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeApplication

/// Shared doubles for Codex IPC writeback path tests (AgentMonitor writeback suites).

/// Empty hook transport: frames/connectionLost end immediately, sendResponse always succeeds.
final class HookTransportSpy: HookFrameSource, @unchecked Sendable {
    let frames: AsyncStream<(HookTransportConnectionID, HookIngestFrame)> =
        AsyncStream { $0.finish() }
    let connectionLost: AsyncStream<HookTransportConnectionID> =
        AsyncStream { $0.finish() }

    func sendResponse(_ data: Data, on connectionID: HookTransportConnectionID) async -> Bool {
        true
    }

    func closeConnection(_ connectionID: HookTransportConnectionID) async {}
}

/// Programmable IPC port: pending results are injected per session, writeback/errors/resets are observable.
actor CodexIPCReplyPortSpy: CodexIPCReplyPort {

    struct Submission: Equatable {
        let conversationID: String
        let requestID: CodexIPCRequestID
        let answers: [String: [String]]
    }

    struct SteerSubmission: Equatable {
        let conversationID: String
        let cwd: String
        let messageText: String
    }

    private(set) var submitted: [Submission] = []
    private(set) var steered: [SteerSubmission] = []
    private(set) var unfollowed: [String] = []
    private(set) var pendingCalls: [String] = []
    private var error: CodexIPCReplyError?
    private let resetContinuation: AsyncStream<Void>.Continuation

    /// Programmable return of pendingQuestions (conversationID → pending list).
    var pendingByConversation: [String: [CodexIPCPendingQuestionRequest]] = [:]

    let connectionDidReset: AsyncStream<Void>

    init() {
        let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
        self.connectionDidReset = stream
        self.resetContinuation = continuation
    }

    func setError(_ error: CodexIPCReplyError?) {
        self.error = error
    }

    /// Pending injection automatically grouped by the conversationID in the return value.
    func setPending(_ pending: [CodexIPCPendingQuestionRequest]) {
        pendingByConversation = Dictionary(grouping: pending, by: \.conversationID)
    }

    func simulateReset() {
        resetContinuation.yield(())
    }

    func pendingQuestions(
        conversationID: String
    ) async throws(CodexIPCReplyError) -> [CodexIPCPendingQuestionRequest] {
        pendingCalls.append(conversationID)
        if let error { throw error }
        return pendingByConversation[conversationID] ?? []
    }

    func submitSteer(
        conversationID: String,
        cwd: String,
        messageText: String
    ) async throws(CodexIPCReplyError) {
        steered.append(
            SteerSubmission(conversationID: conversationID, cwd: cwd, messageText: messageText)
        )
        if let error { throw error }
    }

    func submitUserInput(
        conversationID: String,
        requestID: CodexIPCRequestID,
        answers: [String: [String]]
    ) async throws(CodexIPCReplyError) {
        if let error { throw error }
        submitted.append(
            Submission(conversationID: conversationID, requestID: requestID, answers: answers)
        )
    }

    func unfollow(conversationID: String) async {
        unfollowed.append(conversationID)
    }
}

/// No-op double for the completion / jump ports (fills coordinator constructor parameters).
final class CompletionJumpPortSpy: CompletionNotifier, JumpAnchorExecutionPort, @unchecked Sendable {
    func upsert(presence: AgentPresence) async {}
    func remove(turnID: TurnID) async {}
    func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {}
}
