/// Determines which observations can finish an approval request.
public enum ApprovalResolutionAuthority: String, Sendable, Equatable, Codable {
    case toolOrSource
    case source
}
