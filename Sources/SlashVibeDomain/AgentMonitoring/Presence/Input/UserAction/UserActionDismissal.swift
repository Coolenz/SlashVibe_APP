/// The cancel action the user submits from SlashVibe for a single userAction request.
///
/// decline and cancel are different signals to the MCP server (decline = explicit refusal, the server
/// takes the refusal branch; cancel = interaction withdrawn, and a native close of desktop userVerification is a cancel),
/// both actions are proven reachable. The UI's single button consumes
/// the default action chosen by request type via `UserActionRequest.defaultDismissalAction`
/// (main-window form → decline, original-app verification → cancel), and does not mix the two actions.
public struct UserActionDismissal: Sendable, Equatable {
    public enum Action: String, Sendable, Equatable, Codable {
        case decline
        case cancel
    }

    public enum ValidationError: Error, Sendable, Equatable {
        case dismissalUnavailable
    }

    public let requestID: UserInputID
    public let action: Action

    public init(
        request: UserActionRequest,
        action: Action
    ) throws {
        guard request.responseCapability == .dismissOnly else {
            throw ValidationError.dismissalUnavailable
        }
        self.requestID = request.id
        self.action = action
    }
}
