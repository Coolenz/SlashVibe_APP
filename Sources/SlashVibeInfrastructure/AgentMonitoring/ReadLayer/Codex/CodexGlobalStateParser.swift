import Foundation

/// Pure-function parse of `~/.codex/.codex-global-state.json` → a flattened set of unread thread ids.
///
/// Frame shape (verified on 0.160):
/// `{ "electron-thread-read-state-v1": { "unreadByIdentity": {
///     <identity-hash>: { "<host>:<hash>": [<thread-id>, …] } } } }`.
/// The thread id is the rollout file name uuid (same source as the IPC conversationId and the threads table id).
/// The two key levels are the GUI's account / workspace identity hashes, whose semantics are not expanded — all are flattened
/// and unioned, and the diff recognizes only thread ids.
///
/// Return value semantics have three states:
/// - `nil` = structure unrecognizable (top-level JSON parse failure / either of `electron-thread-read-state-v1`
///   or `unreadByIdentity` missing) — more like a version migration than "all read"; the caller
///   skips this round and leaves the baseline untouched;
/// - empty set = a legitimate state (all unread cleared);
/// - non-empty set = the current full unread set.
/// Shape anomalies at the identity / host level are skipped tolerantly for that branch, without invalidating the whole.
public enum CodexGlobalStateParser {

    static let readStateKey = "electron-thread-read-state-v1"
    static let unreadByIdentityKey = "unreadByIdentity"

    public static func unreadThreadIDs(from data: Data) -> Set<String>? {
        guard let object = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let readState = object[readStateKey] as? [String: Any],
              let byIdentity = readState[unreadByIdentityKey] as? [String: Any]
        else { return nil }
        var ids = Set<String>()
        for hostMap in byIdentity.values {
            guard let threadLists = hostMap as? [String: Any] else { continue }
            for value in threadLists.values {
                guard let threadIDs = value as? [String] else { continue }
                ids.formUnion(threadIDs)
            }
        }
        return ids
    }
}
