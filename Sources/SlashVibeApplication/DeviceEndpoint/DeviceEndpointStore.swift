import Combine
import SlashVibeDomain
import SlashVibeDeviceProtocols

@MainActor
public protocol DeviceEndpointSource: AnyObject {
    var endpointRegistry: DeviceEndpointRegistry { get }
    var endpointRegistryPublisher: AnyPublisher<DeviceEndpointRegistry, Never> { get }
}

public struct DeviceEndpointConnectionStateIngestion: Sendable, Equatable {
    public let accepted: Bool
    public let currentEndpoint: DeviceEndpointSnapshot

    public var currentBindingGeneration: EndpointBindingGeneration {
        currentEndpoint.bindingGeneration
    }

    public init(accepted: Bool, currentEndpoint: DeviceEndpointSnapshot) {
        self.accepted = accepted
        self.currentEndpoint = currentEndpoint
    }
}

@MainActor
public final class DeviceEndpointStore: ObservableObject, DeviceEndpointSource {
    public static let primaryScreenEndpointID = LogicalEndpointID(rawValue: "primary-screen")

    @Published public private(set) var snapshot: DeviceEndpointRegistry

    public var endpointRegistry: DeviceEndpointRegistry { snapshot }
    public var endpointRegistryPublisher: AnyPublisher<DeviceEndpointRegistry, Never> {
        $snapshot.eraseToAnyPublisher()
    }

    public init() {
        let screenDescriptor = EndpointDescriptor(
            logicalEndpointID: Self.primaryScreenEndpointID,
            role: .screen
        )
        self.snapshot = DeviceEndpointRegistry(endpoints: [
            Self.primaryScreenEndpointID: DeviceEndpointSnapshot(descriptor: screenDescriptor),
        ])
    }

    @discardableResult
    public func ingestScreenConnectionState(
        _ state: ScreenConnectionState
    ) -> DeviceEndpointConnectionStateIngestion {
        let endpointID = Self.primaryScreenEndpointID
        let current = snapshot[endpointID]
        var events: [DeviceEndpointEvent] = []

        if let generation = state.bindingGeneration,
           current == nil || generation > (current?.bindingGeneration ?? .initial) {
            events.append(.bindingStarted(
                descriptor: EndpointDescriptor(logicalEndpointID: endpointID, role: .screen),
                trust: nil,
                generation: generation
            ))
        }

        let generation = state.bindingGeneration ?? current?.bindingGeneration ?? .initial

        switch state.phase {
        case .discovering, .connecting:
            if state.bindingGeneration != nil || generation == .initial {
                events.append(.statusChanged(endpointID: endpointID, generation: generation, status: .connecting))
            }

        case .ready:
            guard state.bindingGeneration != nil else { break }
            guard state.deviceInfo != nil else {
                events.append(.statusChanged(endpointID: endpointID, generation: generation, status: .degraded))
                break
            }
            events.append(.ready(
                descriptor: EndpointDescriptor(
                    logicalEndpointID: endpointID,
                    role: .screen
                ),
                trust: nil,
                generation: generation
            ))

        case .disconnected:
            if state.bindingGeneration != nil || generation == .initial {
                events.append(.statusChanged(
                    endpointID: endpointID,
                    generation: generation,
                    status: .disconnected
                ))
            }
        case .degraded:
            if state.bindingGeneration != nil || generation == .initial {
                events.append(.statusChanged(
                    endpointID: endpointID,
                    generation: generation,
                    status: .degraded
                ))
            }
        case .failed:
            if state.bindingGeneration != nil || generation == .initial {
                events.append(.statusChanged(
                    endpointID: endpointID,
                    generation: generation,
                    status: .failed
                ))
            }
        }

        let accepted = apply(events)
        return DeviceEndpointConnectionStateIngestion(
            accepted: accepted,
            currentEndpoint: snapshot[endpointID]!
        )
    }

    private func apply(_ events: [DeviceEndpointEvent]) -> Bool {
        guard !events.isEmpty else { return false }
        var next = snapshot
        for event in events {
            let reduction = DeviceEndpointReducer.reduce(event, in: next)
            guard reduction.disposition == .applied else { return false }
            next = reduction.registry
        }
        if next != snapshot {
            snapshot = next
        }
        return true
    }
}
