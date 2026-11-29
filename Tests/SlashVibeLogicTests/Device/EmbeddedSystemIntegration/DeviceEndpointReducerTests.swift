import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

@Suite
struct DeviceEndpointReducerTests {
    private let screenID = LogicalEndpointID(rawValue: "primary-screen")
    private let controllerID = LogicalEndpointID(rawValue: "primary-controller")

    @Test
    func screenReconnectDoesNotChangeControllerSession() throws {
        var registry = DeviceEndpointRegistry()
        registry = DeviceEndpointReducer.reduce(
            .bindingStarted(
                descriptor: descriptor(screenID, role: .screen),
                trust: nil,
                generation: EndpointBindingGeneration(rawValue: 1)
            ),
            in: registry
        ).registry
        registry = DeviceEndpointReducer.reduce(
            .bindingStarted(
                descriptor: descriptor(controllerID, role: .screen),
                trust: .paired,
                generation: EndpointBindingGeneration(rawValue: 1)
            ),
            in: registry
        ).registry
        let controllerBefore = try #require(registry[controllerID])
        let screenGeneration = try #require(registry[screenID]?.bindingGeneration)

        registry = DeviceEndpointReducer.reduce(
            .statusChanged(
                endpointID: screenID,
                generation: screenGeneration,
                status: .disconnected
            ),
            in: registry
        ).registry
        registry = DeviceEndpointReducer.reduce(
            .bindingStarted(
                descriptor: descriptor(screenID, role: .screen),
                trust: nil,
                generation: EndpointBindingGeneration(rawValue: 2)
            ),
            in: registry
        ).registry
        let screenAfterReconnect = try #require(registry[screenID])

        #expect(registry[controllerID] == controllerBefore)
        #expect(screenAfterReconnect.bindingGeneration.rawValue == screenGeneration.rawValue + 1)

        let controllerGeneration = controllerBefore.bindingGeneration
        registry = DeviceEndpointReducer.reduce(
            .statusChanged(
                endpointID: controllerID,
                generation: controllerGeneration,
                status: .disconnected
            ),
            in: registry
        ).registry
        registry = DeviceEndpointReducer.reduce(
            .bindingStarted(
                descriptor: descriptor(controllerID, role: .screen),
                trust: .paired,
                generation: EndpointBindingGeneration(rawValue: 2)
            ),
            in: registry
        ).registry

        #expect(registry[screenID] == screenAfterReconnect)
        #expect(registry[controllerID]?.bindingGeneration.rawValue == controllerGeneration.rawValue + 1)
    }

    @Test
    func failedClearsBindingIdentityButRetainsKnownTrust() throws {
        let generation = EndpointBindingGeneration(rawValue: 3)
        let identity = DeviceInstanceIdentity(rawValue: "physical-screen")
        var registry = DeviceEndpointReducer.reduce(
            .bindingStarted(descriptor: EndpointDescriptor(logicalEndpointID: screenID, deviceInstanceIdentity: identity, role: .screen), trust: .paired, generation: generation),
            in: DeviceEndpointRegistry()
        ).registry
        registry = DeviceEndpointReducer.reduce(
            .ready(
                descriptor: EndpointDescriptor(
                    logicalEndpointID: screenID,
                    deviceInstanceIdentity: identity,
                    role: .screen
                ),
                trust: .paired,
                generation: generation
            ),
            in: registry
        ).registry
        let result = DeviceEndpointReducer.reduce(.statusChanged(endpointID: screenID, generation: generation, status: .failed), in: registry)
        let endpoint = try #require(result.registry[screenID])

        #expect(endpoint.status == .failed)
        #expect(endpoint.descriptor.deviceInstanceIdentity == nil)
        #expect(endpoint.trust == .paired)
    }

    @Test
    func newBindingWithUnknownTrustDoesNotInheritOldTrust() throws {
        let screen = EndpointDescriptor(logicalEndpointID: screenID, deviceInstanceIdentity: DeviceInstanceIdentity(rawValue: "old"), role: .screen)
        var registry = DeviceEndpointReducer.reduce(.bindingStarted(descriptor: screen, trust: .authenticated, generation: EndpointBindingGeneration(rawValue: 1)), in: DeviceEndpointRegistry()).registry
        registry = DeviceEndpointReducer.reduce(.statusChanged(endpointID: screenID, generation: EndpointBindingGeneration(rawValue: 1), status: .disconnected), in: registry).registry
        let result = DeviceEndpointReducer.reduce(.bindingStarted(descriptor: EndpointDescriptor(logicalEndpointID: screenID, role: .screen), trust: nil, generation: EndpointBindingGeneration(rawValue: 2)), in: registry)
        let endpoint = try #require(result.registry[screenID])

        #expect(endpoint.trust == nil)
        #expect(endpoint.descriptor.deviceInstanceIdentity == nil)
        #expect(endpoint.bindingGeneration.rawValue == 2)
    }

    private func descriptor(_ id: LogicalEndpointID, role: EndpointRole?) -> EndpointDescriptor {
        EndpointDescriptor(logicalEndpointID: id, role: role)
    }
}
