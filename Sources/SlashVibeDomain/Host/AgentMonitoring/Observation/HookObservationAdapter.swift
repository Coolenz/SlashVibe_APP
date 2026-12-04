import Foundation

/// Provider hook frame parsing port: parses one raw payload frame into a typed `AgentObservation`.
///
/// The concrete provider adapters are created and injected by `SlashVibeApp/Composition`;
/// Application dispatches only by `AgentProduct` and does not depend on Infrastructure's concrete adapter types.
public protocol HookObservationAdapter: Sendable {
    /// Parse one hook event frame. On failure, returns a readable rejection reason that carries no raw payload.
    static func observations(
        frameID: String,
        payload: Data,
        context: HookInvocationContext,
        deliveryMode: DeliveryMode,
        observedAt: Date
    ) -> Result<[AgentObservation], HookAdapterRejection>
}
