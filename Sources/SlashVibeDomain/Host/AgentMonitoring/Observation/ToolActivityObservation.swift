import Foundation

/// An observation a source provides for one specific tool invocation in the current turn.
///
/// Infrastructure normalizes the product's tool_use_id / call_id and similar fields into activityKey.
/// Application no longer rewrites this value; it only combines the TurnID corresponding to the Payload and the `.tool` kind
/// to construct the full TurnActivityID.
///
/// A Tool observation does **not** carry an approval identity, and does **not** mean an approval has been resolved:
/// the Claude/Codex sequence is `PreToolUse` → (blocking) `PermissionRequest` → `PostToolUse`,
/// and Pre arriving first cannot declare "approved on the source side". The Permission→Tool binding is done by Infrastructure when the
/// Permission arrives (`UserInputActivityObservation.requestKey` =
/// this Tool's `activityKey`); Application writes back on Permission reduction
/// `ToolActivity.approvalRequestID`.
public struct ToolActivityObservation: Sendable, Equatable, Codable {
    public let activityKey: String
    public let update: ToolActivityUpdate

    public init(
        activityKey: String,
        update: ToolActivityUpdate
    ) {
        precondition(!activityKey.isEmpty, "activityKey must not be empty")
        if case .failed(let text) = update {
            precondition(
                text?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty != true,
                "failure text must be nil or contain visible text"
            )
        }

        self.activityKey = activityKey
        self.update = update
    }
}
