import Foundation
import SlashVibeDomain

/// Reduction input for liveness judgment: one piece of session evidence + the uniformly stamped probe tick time.
///
/// Scan domain = tool-reachable domain: the merged judgment is produced by the evidence source (`ProbeMerge`), stamped with `checkedAt` by
/// `SessionLivenessScanner`, and fed to `LivenessReducer` through
/// `AgentMonitorCoordinator.ingest(_ liveness:)`.
/// Identity and reliability are both in `liveness`; this type derives none of them.
public struct SessionLivenessEvent: Sendable, Equatable {
    public let sessionID: SessionID
    public let liveness: MergedLiveness
    public let checkedAt: Date

    public init(
        sessionID: SessionID,
        liveness: MergedLiveness,
        checkedAt: Date
    ) {
        self.sessionID = sessionID
        self.liveness = liveness
        self.checkedAt = checkedAt
    }
}
