import Foundation

/// Mapping port between sessions ↔ rollout/transcript files (ingress broadcast).
///
/// `CodexRolloutIngress` / `ClaudeTranscriptIngress` hold this mapping while tracking files;
/// the liveness evidence source (the Infrastructure implementation of `SessionLivenessEvidenceSource`) uses it to
/// enumerate sessions in the coverage domain and locate their tracked files. Placed in Domain: Infrastructure's ingress,
/// the evidence source implementation and Application's consumers do not depend on one another.
public protocol RolloutSessionLocationSource: Sendable {
    /// Currently tracked session → file path. Sessions with no file (direct-event sessions) are not listed.
    func mappedRolloutFiles() async -> [SessionID: URL]
}
