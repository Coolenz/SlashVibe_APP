import Foundation
import SlashVibeDomain

/// The input handed to Application after `AgentMonitorBridgeIngress` / `AgentWritebackCoordinator` detects that the response route of some pending writeBack request has become invalid.
///
/// This is a capability revocation, not a fact produced by the agent, so it is not wrapped as an `AgentObservation`.
/// The Registry downgrades requests that are still pending and `.writeBack` to `.sourceOnly`, without draining,
/// auto-approving/denying, or marking the Session/Turn failed.
public struct ResponseRouteUnavailable: Sendable, Equatable {
    public let sessionID: SessionID
    public let inputID: UserInputID
    public let detectedAt: Date

    public init(
        sessionID: SessionID,
        inputID: UserInputID,
        detectedAt: Date
    ) {
        self.sessionID = sessionID
        self.inputID = inputID
        self.detectedAt = detectedAt
    }
}
