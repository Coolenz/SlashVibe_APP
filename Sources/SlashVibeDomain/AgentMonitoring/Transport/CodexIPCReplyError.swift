/// Domain errors for Codex IPC follower writeback.
///
/// Raw provider-side failures (errno, timeout details, raw frames) are logged by Infrastructure itself
/// and do not enter this type; Application maps only explainable semantics to the routing layer.
public enum CodexIPCReplyError: Error, Sendable, Equatable {
    /// `~/.codex/ipc/ipc.sock` is missing or has no listener — Codex desktop is not running.
    case socketUnavailable

    /// initialize failed or timed out.
    case handshakeFailed

    /// No session snapshot was received within the time limit after follow — the session does not belong to the desktop app (CLI session / already ended).
    case snapshotTimeout

    /// The connection dropped during read / write.
    case connectionLost

    /// The writeback request was rejected by the router or timed out (the connection is still alive).
    case submitFailed
}
