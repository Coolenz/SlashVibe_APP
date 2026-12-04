/// A decision the user submits from SlashVibe for a single approval request.
public struct ApprovalSubmission: Sendable, Equatable {
    public enum ValidationError: Error, Sendable, Equatable {
        case writeBackUnavailable
        case persistenceUnavailable
    }

    public let requestID: UserInputID
    public let decision: ApprovalDecision

    /// Validity tier of the approval; nil = allow once. Must match request.availablePersistence.
    /// Meaningful only when decision == .approve; always nil for deny.
    public let persistence: ApprovalPersistence?

    public init(
        request: ApprovalRequest,
        decision: ApprovalDecision,
        persistence: ApprovalPersistence? = nil
    ) throws {
        guard request.responseCapability == .writeBack else {
            throw ValidationError.writeBackUnavailable
        }
        if let persistence {
            guard decision == .approve, request.availablePersistence.contains(persistence) else {
                throw ValidationError.persistenceUnavailable
            }
        }
        self.requestID = request.id
        self.decision = decision
        self.persistence = persistence
    }
}
