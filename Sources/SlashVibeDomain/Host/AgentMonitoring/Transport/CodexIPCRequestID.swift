/// The JSON-RPC RequestId that a Codex IPC follower writeback must carry.
///
/// The `id` of a pending request in the IPCRouter snapshot is a String|int two-state; on writeback the type must be kept
/// as is: an integer id sent as a string is silently dropped by the app-server — the router side only replies
/// `{ok:true}` (meaning dispatched), and the false positive is only exposed at the rollout (measured on a real device).
public enum CodexIPCRequestID: Hashable, Sendable {
    case int(Int)
    case string(String)
}
