/// Outbound port for Codex IPC follower writeback (write-only; v1 does not subscribe to the IPC event stream).
///
/// Channel semantics:
/// connect UDS → initialize → broadcast follow → desktop pushes back the current session snapshot →
/// take the pending question's JSON-RPC id from the snapshot requests[] → write back the answer.
/// The display source of truth is still carried by rollout observation; this port exists only to obtain a handle for writeback and deliver the answer.
public protocol CodexIPCReplyPort: Sendable {

    /// Follow the specified session and wait for one current snapshot, returning the pending question requests in it.
    /// Calling repeatedly for an already-followed session re-sends the follow broadcast to get a new snapshot (follow is idempotent).
    func pendingQuestions(
        conversationID: String
    ) async throws(CodexIPCReplyError) -> [CodexIPCPendingQuestionRequest]

    /// Write back the answer. answers key = codex question id (== questionKey),
    /// value = the label of the selected option (the text itself for a freeText question).
    /// `requestID` must carry the JSON type from the snapshot unchanged.
    func submitUserInput(
        conversationID: String,
        requestID: CodexIPCRequestID,
        answers: [String: [String]]
    ) async throws(CodexIPCReplyError)

    /// Async-question writeback: injects a marker envelope message via `thread-follower-steer-turn`.
    /// `cwd` is used to construct `restoreMessage` (minimum required: cwd + context.workspaceRoots).
    /// Before submitting, the caller should ensure the request still belongs to an in-progress turn; when the turn has ended the host rejects ("active
    /// turn already ended") — mapped to an ordinary submission failure.
    func submitSteer(
        conversationID: String,
        cwd: String,
        messageText: String
    ) async throws(CodexIPCReplyError)

    /// Unfollow (called when the question drains). After all sessions are unfollowed
    /// the client may disconnect on its own; the connection lifecycle is held by the implementation itself.
    func unfollow(conversationID: String) async

    /// Connection-disconnect notification: the writeback handles of all followed sessions become invalid with it,
    /// and the consumer should remove all IPC routes and produce route-unavailable.
    var connectionDidReset: AsyncStream<Void> { get }
}
