/// The response choice the user submits from SlashVibe for a single plan approval request.
///
/// `responseOptionKey` must match one `PlanApprovalResponseOption.key` of the request;
/// when an `allowsFeedback` option is matched `feedback` is required, and for the other options it must be nil.
/// The concrete choice exists only on the transient submission→wire path; after a successful writeback the request becomes
/// not pending, and Presence does not store the choice result.
public struct PlanApprovalSubmission: Sendable, Equatable {
    public enum ValidationError: Error, Sendable, Equatable {
        case writeBackUnavailable
        case unknownResponseID
        case feedbackRequired
        case feedbackNotAllowed
    }

    public let requestID: UserInputID
    public let responseOptionKey: String
    /// The original user feedback carried by a revise-type option (non-empty after trim).
    public let feedback: String?

    public init(
        request: PlanApprovalRequest,
        responseOptionKey: String,
        feedback: String? = nil
    ) throws {
        guard request.responseCapability == .writeBack else {
            throw ValidationError.writeBackUnavailable
        }
        guard let option = request.responseOptions.first(where: { $0.key == responseOptionKey }) else {
            throw ValidationError.unknownResponseID
        }
        let trimmedFeedback = feedback?.trimmingCharacters(in: .whitespacesAndNewlines)
        if option.allowsFeedback {
            guard let trimmed = trimmedFeedback, !trimmed.isEmpty else {
                throw ValidationError.feedbackRequired
            }
            self.feedback = trimmed
        } else {
            if let trimmed = trimmedFeedback, !trimmed.isEmpty {
                throw ValidationError.feedbackNotAllowed
            }
            self.feedback = nil
        }
        self.requestID = request.id
        self.responseOptionKey = responseOptionKey
    }
}
