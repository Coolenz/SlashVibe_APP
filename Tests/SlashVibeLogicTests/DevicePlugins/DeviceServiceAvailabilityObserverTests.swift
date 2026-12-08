import Foundation
import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import Testing

// Device availability behavior surface: ADR 0008 decision 8 -- the edge where the device leaves ready makes the two device services
// each take back their capability; reconnecting and hold states do not disturb sessions. ADR 0008 "device endpoint mutual exclusion" decision -- the real device and the simulated
// device are mutually exclusive, the real device first; an endpoint change goes unavailable edge first and then ready edge, and the session in the device slot is released on the display surface it was opened on.

private func waitUntil(
    timeout: TimeInterval = 5,
    sourceLocation: SourceLocation = #_sourceLocation,
    _ condition: @escaping @Sendable () async -> Bool
) async throws {
    await eventuallyHolds(timeout: .seconds(timeout), sourceLocation: sourceLocation, condition)
}

/// Latest value of the endpoint subscription stream.
actor EndpointCollector {
    private(set) var latest: DeviceServiceAvailabilityObserver.Endpoint?

    func collect(_ stream: AsyncStream<DeviceServiceAvailabilityObserver.Endpoint?>) {
        Task {
            for await endpoint in stream {
                self.latest = endpoint
            }
        }
    }
}

@Suite
struct DeviceServiceAvailabilityObserverTests {
    private struct Environment {
        let availability: DeviceServiceAvailabilityObserver
        let connectionStates: AsyncStream<ScreenConnectionState>.Continuation
        let display: DevicePluginDisplayCoordinator
        let linkServer: StubLinkServer
        let micAccess: DeviceMicAccessCoordinator
        let displaySink: StubDisplaySink
        let logicalDisplaySink: StubDisplaySink
        let simulatorDisplaySink: StubDisplaySink?
    }

    private func makeEnvironment(
        simulatorDisplaySink: StubDisplaySink? = nil
    ) async -> Environment {
        let linkServer = StubLinkServer()
        let displaySink = StubDisplaySink()
        let logicalDisplaySink = StubDisplaySink()
        let micAccess = DeviceMicAccessCoordinator()
        let display = DevicePluginDisplayCoordinator(
            linkServer: linkServer,
            displaySink: displaySink,
            speakerSink: StubSpeakerSink(),
            logicalDisplaySink: logicalDisplaySink)
        let micIngress = DeviceMicPluginIngress(
            linkServer: linkServer,
            micAccess: micAccess,
            isDeviceMicrophoneAvailable: { true },
            isSystemInputAvailable: { true },
            isMicrophonePermissionGranted: { true })
        let (states, continuation) = AsyncStream.makeStream(of: ScreenConnectionState.self)
        let availability = DeviceServiceAvailabilityObserver(
            connectionStates: states,
            display: display,
            micIngress: micIngress,
            physicalDisplaySink: displaySink,
            simulatorDisplaySink: simulatorDisplaySink)
        await display.start()
        await micIngress.start()
        await availability.start()
        return Environment(
            availability: availability,
            connectionStates: continuation,
            display: display,
            linkServer: linkServer,
            micAccess: micAccess,
            displaySink: displaySink,
            logicalDisplaySink: logicalDisplaySink,
            simulatorDisplaySink: simulatorDisplaySink)
    }

    private func state(_ phase: ScreenConnectionPhase) -> ScreenConnectionState {
        ScreenConnectionState(phase: phase)
    }

    /// Display source state currently published by the on-screen display service (a new subscriber immediately receives the current value).
    private func displayState(
        _ display: DevicePluginDisplayCoordinator
    ) async -> DevicePluginDisplayState {
        var iterator = await display.makeStateStream().makeAsyncIterator()
        return await iterator.next() ?? DevicePluginDisplayState()
    }

    @Test(arguments: [
        (true, true, DeviceServiceAvailabilityObserver.Endpoint.physicalDevice),
        (true, false, .physicalDevice),
        (false, true, .simulator),
        (false, false, nil),
    ])
    func physicalDeviceWinsOverSimulator(
        physicalDeviceReady: Bool,
        simulatorPresent: Bool,
        expected: DeviceServiceAvailabilityObserver.Endpoint?
    ) {
        #expect(DeviceServiceAvailabilityObserver.activeEndpoint(
            physicalDeviceReady: physicalDeviceReady,
            simulatorPresent: simulatorPresent) == expected)
    }

    @Test
    func simulatorEndpointFlagFollowsTheActiveEndpoint() async throws {
        // The availability flag subscribed by deviceMic follows the current endpoint: true when the simulated device takes over, false after the real device becomes ready and takes it back.
        let simulatorSink = StubDisplaySink()
        await simulatorSink.setActivation(.active(fps: 30, parameters: .current))
        let environment = await makeEnvironment(simulatorDisplaySink: simulatorSink)
        let endpoints = EndpointCollector()
        await endpoints.collect(await environment.availability.makeEndpointStream())

        #expect(await environment.availability.isSimulatorEndpointActive() == false)
        await environment.availability.setSimulatorPresent(true)
        try await waitUntil { await endpoints.latest == .simulator }
        #expect(await environment.availability.isSimulatorEndpointActive() == true)

        environment.connectionStates.yield(state(.ready))
        try await waitUntil { await endpoints.latest == .physicalDevice }
        #expect(await environment.availability.isSimulatorEndpointActive() == false)
    }

    @Test
    func endpointChangeReleasesOnTheOldSurfaceBeforeReadyOnTheNewOne() async throws {
        // The simulated device is present and the real device is not ready: it takes over the device services, and the session in the device slot is opened on its display surface.
        let simulatorSink = StubDisplaySink()
        await simulatorSink.setActivation(.active(fps: 30, parameters: .current))
        let environment = await makeEnvironment(simulatorDisplaySink: simulatorSink)
        let endpoints = EndpointCollector()
        await endpoints.collect(await environment.availability.makeEndpointStream())
        await environment.availability.setSimulatorPresent(true)
        try await waitUntil { await endpoints.latest == .simulator }
        await environment.linkServer.emitControl(.displayStartRequested(pluginID: "a.alpha", fps: 30))
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").contains(.started(parameters: .current, fps: 30))
        }
        #expect(await simulatorSink.activateFPSRequests == [30])
        #expect(await environment.displaySink.activateFPSRequests.isEmpty)
        // Select back the built-in source on the simulated device: the session is released on the simulated display surface.
        await environment.display.updateCandidates([
            DisplayCandidate(pluginID: "a.alpha", displayName: "Alpha"),
        ])
        await environment.display.selectNextSource()
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").contains(.stopped(.switched))
        }
        #expect(await displayState(environment.display).selection == .builtin)
        #expect(await simulatorSink.deactivateCount == 1)

        // The real device is ready: the simulated device yields. A source selected on the simulated device is not carried over to the real device.
        await environment.displaySink.setActivation(.active(fps: 30, parameters: .current))
        environment.connectionStates.yield(state(.ready))
        try await waitUntil { await endpoints.latest == .physicalDevice }
        #expect(await displayState(environment.display).selection == .automatic)
        #expect(await environment.displaySink.deactivateCount == 0)

        // The real device leaves: the simulated device takes over again, the session is released on the real device's display surface, and the simulated display surface is not touched.
        await environment.linkServer.emitControl(.displayStartRequested(pluginID: "a.alpha", fps: 30))
        try await waitUntil { await environment.displaySink.activateFPSRequests == [30] }
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").filter {
                if case .started = $0 { return true }
                return false
            }.count == 2
        }
        environment.connectionStates.yield(state(.disconnected))
        try await waitUntil { await endpoints.latest == .simulator }
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").contains(.stopped(.deviceUnavailable))
        }
        #expect(await environment.displaySink.deactivateCount == 1)
        // A session newly opened while the real device holds the takeover lands on the real device's display surface: the simulated display surface has never been opened since it yielded.
        #expect(await simulatorSink.activateFPSRequests == [30])
        #expect(await simulatorSink.deactivateCount == 1)
    }

    @Test
    func leavingReadyEndsDisplaySessionAndMicSubscription() async throws {
        let environment = await makeEnvironment()
        await environment.displaySink.setActivation(.active(fps: 30, parameters: .current))
        await environment.linkServer.emitControl(.displayStartRequested(pluginID: "a.alpha", fps: 30))
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha")
                .contains(.started(parameters: .current, fps: 30))
        }
        await environment.linkServer.emitMicCommand(.subscribeRequested(pluginID: "a.beta", origin: .deviceMic))
        try await waitUntil {
            await environment.linkServer.micNotices(to: "a.beta").contains(.subscribed(format: .linear16Mono16k, origin: .deviceMic))
        }

        environment.connectionStates.yield(state(.ready))
        environment.connectionStates.yield(state(.disconnected))

        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").contains(.stopped(.deviceUnavailable))
        }
        try await waitUntil {
            await environment.linkServer.micNotices(to: "a.beta").contains(.stopped(.deviceUnavailable))
        }
    }

    @Test
    func stayingReadyOrReconnectingDoesNotDisturbSessions() async throws {
        let environment = await makeEnvironment()
        await environment.displaySink.setActivation(.active(fps: 30, parameters: .current))
        await environment.linkServer.emitControl(.displayStartRequested(pluginID: "a.alpha", fps: 30))
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha")
                .contains(.started(parameters: .current, fps: 30))
        }
        await environment.linkServer.emitMicCommand(.subscribeRequested(pluginID: "a.beta", origin: .deviceMic))
        try await waitUntil {
            await environment.linkServer.micNotices(to: "a.beta").contains(.subscribed(format: .linear16Mono16k, origin: .deviceMic))
        }

        let endpoints = EndpointCollector()
        await endpoints.collect(await environment.availability.makeEndpointStream())
        environment.connectionStates.yield(state(.ready))
        environment.connectionStates.yield(state(.ready))
        await eventuallyHolds { await endpoints.latest == .physicalDevice }
        // wait-exempt: a quiet period: repeated ready states disturb neither display nor mic for 100 ms.
        for _ in 0..<100 {
            let deactivates = await environment.displaySink.deactivateCount
            let micCount = await environment.linkServer.micNotices(to: "a.beta").count
            if deactivates != 0 || micCount != 1 { break }
            try await Task.sleep(for: .milliseconds(1))
        }

        // The hold state does not trigger: the session and subscription are both still there.
        #expect(await environment.displaySink.deactivateCount == 0)
        #expect(await environment.linkServer.micNotices(to: "a.beta").count == 1)
    }

    @Test
    func deviceArrivalReplacesLogicalSessionWithPhysical() async throws {
        let environment = await makeEnvironment()
        await environment.logicalDisplaySink.setActivation(.active(fps: 30, parameters: .current))
        await environment.display.setPreviewedPlugin("a.alpha")
        await environment.linkServer.emitControl(.displayStartRequested(pluginID: "a.alpha", fps: 30))
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha")
                .contains(.started(parameters: .current, fps: 30))
        }

        // The real device returns to ready: the logical session yields -- terminal state first, then displayAvailable, and a plugin re-applying
        // immediately lands on the physical surface.
        await environment.displaySink.setActivation(.active(fps: 30, parameters: .current))
        let announcementsBeforeArrival = await environment.linkServer.displayAvailableSent.count
        environment.connectionStates.yield(state(.ready))
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").contains(.stopped(.deviceUnavailable))
        }
        try await waitUntil {
            await environment.linkServer.displayAvailableSent.count == announcementsBeforeArrival + 1
        }

        await environment.linkServer.emitControl(.displayStartRequested(pluginID: "a.alpha", fps: 30))
        try await waitUntil {
            await environment.linkServer.notices(to: "a.alpha").filter {
                if case .started = $0 { return true }
                return false
            }.count == 2
        }
        await environment.linkServer.emitFrame(
            DevicePluginFrameEvent(pluginID: "a.alpha", jpeg: DevicePluginDisplayFrameFixture.baselineJPEG()))
        try await waitUntil { await environment.displaySink.submitted.count == 1 }
    }
}
