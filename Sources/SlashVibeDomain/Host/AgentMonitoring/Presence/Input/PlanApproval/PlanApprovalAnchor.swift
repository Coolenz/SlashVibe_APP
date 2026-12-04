/// Identity anchor of a plan approval request within a turn.
///
/// Distinguishes two sources:
/// - Claude: gates the `ExitPlanMode` tool call, `key` = that Tool's `activityKey`
///   (`tool_use_id`), and equals `UserInputID.requestKey`; `toolName` lets the binder
///   match the `PreToolUse(ExitPlanMode)` that arrived earlier in the same turn.
/// - Codex: an assistant message carrying `<proposed_plan>`, `key` = `message_id`,
///   and equals `UserInputID.requestKey`; no toolName (Codex does not go through the binder).
///
/// `key` has the same value as `UserInputID.requestKey`; once a logical request first enters Presence it must not change.
public enum PlanApprovalAnchor: Sendable, Equatable, Hashable, Codable {
    case toolActivity(key: String, toolName: String)
    case assistantMessage(key: String)

    public var key: String {
        switch self {
        case .toolActivity(let key, _), .assistantMessage(let key):
            return key
        }
    }

    /// The toolName of a tool-gated anchor, for the binder to match PreToolUse; nil for assistantMessage.
    public var toolName: String? {
        switch self {
        case .toolActivity(_, let toolName):
            return toolName
        case .assistantMessage:
            return nil
        }
    }
}
