/// The user's decision on a single approval request.
public enum ApprovalDecision: Sendable, Equatable, Codable {
    case approve
    case deny
}
