/// Identity of a logical request waiting on the user within a turn.
///
/// `requestKey` identifies **one call instance**, not a content fingerprint:
/// - tool-gated Approval / Question (Claude/Codex hook: `PreToolUse` → `PermissionRequest`):
///   Infrastructure binds the Permission to the PreToolUse that has already appeared in the same turn,
///   `requestKey` = that Tool's `activityKey` (native `tool_use_id` / `call_id`).
/// - other sources that bring their own stable request / call id use it directly.
/// - it is **forbidden** to use `hash(toolName+toolInput)` as the identity: the same command can repeat, and
///   the `tool_input` of Permission and Pre may differ in fields (such as `description`).
/// - once a logical request first enters Presence, its key must not change.
public struct UserInputID: Hashable, Sendable {
    public let turnID: TurnID
    public let kind: UserInputKind
    public let requestKey: String

    public var sessionID: SessionID {
        turnID.sessionID
    }

    public var activityID: TurnActivityID {
        TurnActivityID(
            turnID: turnID,
            kind: .userInput(kind),
            activityKey: requestKey
        )
    }

    public init(
        turnID: TurnID,
        kind: UserInputKind,
        requestKey: String
    ) {
        precondition(!requestKey.isEmpty, "requestKey must not be empty")
        self.turnID = turnID
        self.kind = kind
        self.requestKey = requestKey
    }
}
