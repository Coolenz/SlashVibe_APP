import SlashVibeDomain
import SlashVibeDeviceProtocols

public enum DeviceEndpointEvent: Sendable, Equatable {
    case bindingStarted(
        descriptor: EndpointDescriptor,
        trust: EndpointTrustAssessment?,
        generation: EndpointBindingGeneration
    )
    case statusChanged(
        endpointID: LogicalEndpointID,
        generation: EndpointBindingGeneration,
        status: DeviceEndpointStatus
    )
    case ready(
        descriptor: EndpointDescriptor,
        trust: EndpointTrustAssessment?,
        generation: EndpointBindingGeneration
    )
}

public enum DeviceEndpointEventRejection: Sendable, Equatable {
    case unknownEndpoint(LogicalEndpointID)
    case inactiveGeneration(
        endpointID: LogicalEndpointID,
        generation: EndpointBindingGeneration
    )
    case staleGeneration(
        endpointID: LogicalEndpointID,
        expected: EndpointBindingGeneration,
        received: EndpointBindingGeneration
    )
}

public enum DeviceEndpointEventDisposition: Sendable, Equatable {
    case applied
    case rejected(DeviceEndpointEventRejection)
}

public struct DeviceEndpointReduction: Sendable, Equatable {
    public let registry: DeviceEndpointRegistry
    public let disposition: DeviceEndpointEventDisposition

    public init(
        registry: DeviceEndpointRegistry,
        disposition: DeviceEndpointEventDisposition
    ) {
        self.registry = registry
        self.disposition = disposition
    }
}

public enum DeviceEndpointReducer {
    public static func reduce(
        _ event: DeviceEndpointEvent,
        in registry: DeviceEndpointRegistry
    ) -> DeviceEndpointReduction {
        switch event {
        case .bindingStarted(let descriptor, let trust, let generation):
            if let current = registry[descriptor.logicalEndpointID], generation <= current.bindingGeneration {
                return rejecting(
                    .staleGeneration(
                        endpointID: descriptor.logicalEndpointID,
                        expected: current.bindingGeneration,
                        received: generation
                    ),
                    registry: registry
                )
            }
            let endpoint = DeviceEndpointSnapshot(
                descriptor: descriptor,
                trust: trust,
                bindingGeneration: generation,
                status: .connecting
            )
            return applying(endpoint, to: registry)

        case .statusChanged(let endpointID, let generation, let status):
            guard let current = registry[endpointID] else {
                return rejecting(.unknownEndpoint(endpointID), registry: registry)
            }
            guard current.bindingGeneration == generation else {
                return rejecting(
                    .staleGeneration(
                        endpointID: endpointID,
                        expected: current.bindingGeneration,
                        received: generation
                    ),
                    registry: registry
                )
            }
            if isTerminal(current.status), current.bindingGeneration != .initial {
                return rejecting(
                    .inactiveGeneration(endpointID: endpointID, generation: generation),
                    registry: registry
                )
            }
            let retainsBindingEvidence = status == .ready || status == .degraded
            let descriptor = retainsBindingEvidence
                ? current.descriptor
                : EndpointDescriptor(
                    logicalEndpointID: endpointID,
                    role: current.descriptor.role
                )
            let endpoint = DeviceEndpointSnapshot(
                descriptor: descriptor,
                trust: current.trust,
                bindingGeneration: generation,
                status: status
            )
            return applying(endpoint, to: registry)

        case .ready(let descriptor, let trust, let generation):
            let endpointID = descriptor.logicalEndpointID
            guard let current = registry[endpointID] else {
                return rejecting(.unknownEndpoint(endpointID), registry: registry)
            }
            guard current.bindingGeneration == generation else {
                return rejecting(
                    .staleGeneration(
                        endpointID: endpointID,
                        expected: current.bindingGeneration,
                        received: generation
                    ),
                    registry: registry
                )
            }
            guard !isTerminal(current.status) else {
                return rejecting(
                    .inactiveGeneration(endpointID: endpointID, generation: generation),
                    registry: registry
                )
            }
            let endpoint = DeviceEndpointSnapshot(
                descriptor: descriptor,
                trust: trust,
                bindingGeneration: generation,
                status: .ready
            )
            return applying(endpoint, to: registry)
        }
    }

    private static func applying(
        _ endpoint: DeviceEndpointSnapshot,
        to registry: DeviceEndpointRegistry
    ) -> DeviceEndpointReduction {
        var next = registry
        next.update(endpoint)
        return DeviceEndpointReduction(registry: next, disposition: .applied)
    }

    private static func isTerminal(_ status: DeviceEndpointStatus) -> Bool {
        status == .disconnected || status == .failed
    }

    private static func rejecting(
        _ rejection: DeviceEndpointEventRejection,
        registry: DeviceEndpointRegistry
    ) -> DeviceEndpointReduction {
        DeviceEndpointReduction(registry: registry, disposition: .rejected(rejection))
    }
}
