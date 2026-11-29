/// Stable identity of a specific activity within a turn.
///
/// activityKey is normalized by Observation / Application correlation:
/// - when the product provides a stable invocation ID, it can be used directly
/// - otherwise a repeatably computable synthetic key is used
/// - ToolActivityObservation and TurnActivityID use the same normalized activityKey
/// - when the same activity is observed by multiple sources, it must be normalized to the same key before entering Presence
/// - each independent invocation must have a different key, even if they use the same kind of tool
public struct TurnActivityID: Hashable, Sendable {
    public let turnID: TurnID
    public let kind: TurnActivityKind
    public let activityKey: String

    public init(
        turnID: TurnID,
        kind: TurnActivityKind,
        activityKey: String
    ) {
        precondition(!activityKey.isEmpty, "activityKey must not be empty")
        self.turnID = turnID
        self.kind = kind
        self.activityKey = activityKey
    }
}
