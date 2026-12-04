/// userAction (external-handling reminder) request content provided by a source.
///
/// `elicitationKey` has the same value as the outer `UserInputActivityObservation.requestKey`
/// (the elicitation requestId stringified; the writeback type of the String|int two-state is
/// held by the Infrastructure route as the wire original); requestedAt is provided by the outer layer / Application.
/// Domain does not carry the requestedSchema itself (a summary of form field names is redacted by the adapter and
/// put into prompt.detail).
public struct UserActionRequestObservation: Sendable, Equatable, Codable {
    /// An identity key with the same value as `UserInputID.requestKey` (the elicitation requestId).
    public let elicitationKey: String

    /// The name of the MCP server that initiated the request (wire params `serverName`).
    public let server: String

    /// Whether SlashVibe can currently submit a cancel response (decline / cancel),
    /// determined by IPC route availability; it is not the user's decision.
    public let responseCapability: UserInputResponseCapability

    public let prompt: UserActionPrompt

    public init(
        elicitationKey: String,
        server: String,
        responseCapability: UserInputResponseCapability,
        prompt: UserActionPrompt
    ) {
        precondition(!elicitationKey.isEmpty, "elicitationKey must not be empty")
        precondition(!server.isEmpty, "server must not be empty")
        precondition(
            responseCapability == .dismissOnly || responseCapability == .sourceOnly,
            "UserActionRequestObservation capability must be dismissOnly or sourceOnly"
        )
        self.elicitationKey = elicitationKey
        self.server = server
        self.responseCapability = responseCapability
        self.prompt = prompt
    }
}
