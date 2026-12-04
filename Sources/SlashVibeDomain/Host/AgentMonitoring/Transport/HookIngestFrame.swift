import Foundation

/// The minimal envelope that `HookTransport` / the relay delivers to bridge ingress (`AgentMonitorBridgeIngress`).
///
/// One frame = one hook event. `provider` determines per-provider adapter dispatch; `payload` is the raw hook JSON;
/// `context` is the allowlisted environment the relay captured; `deliveryMode` determines the writeBack expectation;
/// `observedAt` is the time SlashVibe observed the frame (not the time the event occurred, which is in `context.capturedAt`).
///
/// `emitterAncestry` is the sender process's ancestry chain — when the connection is established the transport gets the peer
/// PID from the kernel (`LOCAL_PEERPID`) and walks the chain to set the anchor, shared by frames of the same connection; nil
/// when unavailable (peer already exited, etc.). The anchor is the kernel process table, not any self-reported field.
public struct HookIngestFrame: Sendable, Equatable {
    public let provider: AgentProduct
    public let frameID: String
    public let payload: Data
    public let context: HookInvocationContext
    public let deliveryMode: DeliveryMode
    public let observedAt: Date
    public let emitterAncestry: ProcessAncestry?

    public init(
        provider: AgentProduct,
        frameID: String,
        payload: Data,
        context: HookInvocationContext,
        deliveryMode: DeliveryMode,
        observedAt: Date,
        emitterAncestry: ProcessAncestry? = nil
    ) {
        self.provider = provider
        self.frameID = frameID
        self.payload = payload
        self.context = context
        self.deliveryMode = deliveryMode
        self.observedAt = observedAt
        self.emitterAncestry = emitterAncestry
    }
}
