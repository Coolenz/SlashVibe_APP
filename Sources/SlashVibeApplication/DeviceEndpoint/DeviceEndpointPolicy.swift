import SlashVibeDomain
import SlashVibeDeviceProtocols

/// A generation-scoped Application view of the primary Screen endpoint.
@MainActor
public struct DeviceEndpointPolicy: Sendable, Equatable {
    public let expectedBindingGeneration: EndpointBindingGeneration?
    public let endpoint: DeviceEndpointSnapshot?

    public init(
        registry: DeviceEndpointRegistry,
        expectedBindingGeneration: EndpointBindingGeneration?
    ) {
        self.expectedBindingGeneration = expectedBindingGeneration
        guard let expectedBindingGeneration,
              let endpoint = registry[DeviceEndpointStore.primaryScreenEndpointID],
              endpoint.bindingGeneration == expectedBindingGeneration else {
            self.endpoint = nil
            return
        }
        self.endpoint = endpoint
    }

    public var status: DeviceEndpointStatus? { endpoint?.status }
    public var isReady: Bool { endpoint?.status == .ready }
}
