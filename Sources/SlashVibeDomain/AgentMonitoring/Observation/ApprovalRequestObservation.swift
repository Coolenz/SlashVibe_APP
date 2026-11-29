/// Approval request content provided by a source.
///
/// requestKey identifies the approval; toolActivityKey identifies the gated tool.
public struct ApprovalRequestObservation: Sendable, Equatable, Codable {
    public let requestKey: String
    public let resolutionAuthority: ApprovalResolutionAuthority
    /// The `activityKey` (native tool_use_id / call_id) of the gated Tool within the same turn.
    public let toolActivityKey: String

    /// Whether SlashVibe currently has a usable channel to respond to this request; it is not the user's decision.
    public let responseCapability: UserInputResponseCapability

    /// Validity tiers the Agent declares and SlashVibe allows to be submitted (the intersection after the adapter filters always out of `_meta.persist`);
    /// empty set = allow once only.
    public let availablePersistence: Set<ApprovalPersistence>

    /// The operation content the Agent asks the user to approve.
    public let prompt: ApprovalPrompt

    public init(
        toolActivityKey: String,
        responseCapability: UserInputResponseCapability,
        prompt: ApprovalPrompt,
        requestKey: String? = nil,
        resolutionAuthority: ApprovalResolutionAuthority = .toolOrSource,
        availablePersistence: Set<ApprovalPersistence> = []
    ) {
        precondition(!toolActivityKey.isEmpty, "toolActivityKey must not be empty")
        precondition(
            responseCapability != .dismissOnly,
            "ApprovalRequestObservation capability must be writeBack or sourceOnly"
        )
        self.toolActivityKey = toolActivityKey
        precondition(requestKey?.isEmpty != true, "requestKey must not be empty")
        self.requestKey = requestKey ?? toolActivityKey
        self.resolutionAuthority = resolutionAuthority
        self.responseCapability = responseCapability
        self.availablePersistence = availablePersistence
        self.prompt = prompt
    }

    private enum CodingKeys: String, CodingKey {
        case requestKey, toolActivityKey, resolutionAuthority, responseCapability
        case availablePersistence, prompt
    }

    public init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.init(
            toolActivityKey: try container.decode(String.self, forKey: .toolActivityKey),
            responseCapability: try container.decode(UserInputResponseCapability.self, forKey: .responseCapability),
            prompt: try container.decode(ApprovalPrompt.self, forKey: .prompt),
            requestKey: try container.decodeIfPresent(String.self, forKey: .requestKey),
            resolutionAuthority: try container.decodeIfPresent(ApprovalResolutionAuthority.self, forKey: .resolutionAuthority) ?? .toolOrSource,
            availablePersistence: try container.decodeIfPresent(Set<ApprovalPersistence>.self, forKey: .availablePersistence) ?? []
        )
    }
}
