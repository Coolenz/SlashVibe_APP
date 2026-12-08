import Combine
import Foundation
@testable import SlashVibeApplication
import SlashVibeDomain
import SlashVibeInfrastructure
@testable import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceRuntimeCore
@testable import SlashVibeDeviceClient

@MainActor
@Suite
struct DeviceEndpointStoreTests {
    @Test
    func appStartupDisconnectAndReconnectMapIntoScreenEndpointState() throws {
        let store = DeviceEndpointStore()
        let screenID = DeviceEndpointStore.primaryScreenEndpointID

        #expect(store.snapshot[screenID]?.status == .disconnected)
        #expect(store.snapshot[screenID]?.bindingGeneration == .initial)
        #expect(store.snapshot[screenID]?.descriptor.role == .screen)

        store.ingestScreenConnectionState(ScreenConnectionState(phase: .discovering))
        #expect(store.snapshot[screenID]?.bindingGeneration == .initial)
        #expect(store.snapshot[screenID]?.status == .connecting)

        store.ingestScreenConnectionState(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: EndpointBindingGeneration(rawValue: 1)
        ))
        let firstGeneration = try #require(store.snapshot[screenID]?.bindingGeneration)
        let ready = try #require(store.snapshot[screenID])
        #expect(ready.bindingGeneration == firstGeneration)
        #expect(ready.status == .ready)
        #expect(ready.descriptor.deviceInstanceIdentity == nil)

        store.ingestScreenConnectionState(ScreenConnectionState(
            phase: .disconnected,
            bindingGeneration: firstGeneration
        ))
        #expect(store.snapshot[screenID]?.status == .disconnected)
        #expect(store.snapshot[screenID]?.descriptor.deviceInstanceIdentity == nil)

        store.ingestScreenConnectionState(ScreenConnectionState(
            phase: .connecting,
            bindingGeneration: firstGeneration.advanced()
        ))
        #expect(store.snapshot[screenID]?.bindingGeneration.rawValue == firstGeneration.rawValue + 1)
        #expect(store.snapshot[screenID]?.status == .connecting)

        // Neither discovering nor open-failed issues a new generation.
        let fresh = DeviceEndpointStore()
        fresh.ingestScreenConnectionState(ScreenConnectionState(phase: .discovering))
        fresh.ingestScreenConnectionState(ScreenConnectionState(
            phase: .failed,
            reason: "open failed"
        ))
        #expect(fresh.snapshot[screenID]?.bindingGeneration == .initial)
        #expect(fresh.snapshot[screenID]?.status == .failed)
    }

    @Test
    func readyMappingPublishesOneConsolidatedSnapshot() {
        let store = DeviceEndpointStore()
        var publishCount = 0
        let observation = store.objectWillChange.sink { publishCount += 1 }
        defer { observation.cancel() }

        store.ingestScreenConnectionState(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: EndpointBindingGeneration(rawValue: 1)
        ))

        #expect(publishCount == 1)
    }
    @Test
    func simulatedKeysTravelTheDeviceInboundPathAndStopOnceTheRealDeviceTakesOver() async throws {
        // When the simulated device is the device endpoint, its keys take the same path as the real device's inbound events; once the real device is ready it yields,
        // and input reported afterwards with the old generation is rejected by the inbound gate (ADR 0008, "Device endpoint mutual exclusion" decision).
        let transport = EndpointTransportDouble()
        let simulated = SimulatedEndpointStub()
        let arbitration = AsyncStream<DeviceServiceAvailabilityObserver.Endpoint?>.makeStream()
        let endpoint = ActiveDeviceEndpoint(
            transport: transport, projectionPublisher: simulated, diagnostics: NoInputDiagnostics(),
            pluginInput: NoInputDiagnostics(), simulated: simulated)
        endpoint.follow(arbitration.stream)
        var physicalControlEvents: [PhysicalControlEventKind] = []
        let coordinator = makeDisplayCoordinator(
            transport: endpoint,
            store: DeviceEndpointStore(),
            publisher: endpoint,
            physicalControlEventHandler: { physicalControlEvents.append($0) }
        )
        coordinator.start()

        arbitration.continuation.yield(.simulator)
        try await eventually { coordinator.connectionState.phase == .ready }
        let simulatedGeneration = try #require(coordinator.connectionState.bindingGeneration)
        simulated.emit(.physicalInput(physicalInput(.key3Down, sequence: 1)), generation: simulatedGeneration)
        simulated.emit(.physicalInput(physicalInput(.key3Up, sequence: 2)), generation: simulatedGeneration)
        try await eventually { physicalControlEvents == [.dismissSelected] }

        // After the real device is ready, arbitration switches back to it: the availability observer watches the runtime port's own connection state.
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: EndpointBindingGeneration(rawValue: 1)
        ))
        arbitration.continuation.yield(.physicalDevice)
        try await eventually { coordinator.connectionState.deviceInfo?.transportKind == .cdc }
        try await eventually { simulated.bindingGeneration == nil }
        simulated.emit(.physicalInput(physicalInput(.key3Down, sequence: 3)), generation: simulatedGeneration)
        simulated.emit(.physicalInput(physicalInput(.key3Up, sequence: 4)), generation: simulatedGeneration)
        // wait-exempt: a quiet period: stale simulated keys produce no event for 50 ms.
        for _ in 0..<50 where physicalControlEvents == [.dismissSelected] {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(physicalControlEvents == [.dismissSelected])

        await coordinator.stop()
    }

    @Test
    func displayCoordinatorStillIngestsInboundEventsAfterStopStartCycle() async throws {
        // Gate deactivation guard (logout → re-login): stop cancels inbound consumption and start resubscribes;
        // physical input after re-login is routed to physicalControlEventHandler as usual — if the inbound stream were burnt out,
        // keys after re-login would never arrive.
        let transport = EndpointTransportDouble()
        var physicalControlEvents: [PhysicalControlEventKind] = []
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            physicalControlEventHandler: { physicalControlEvents.append($0) }
        )

        let generation1 = EndpointBindingGeneration(rawValue: 1)
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation1
        ))
        try await eventually { coordinator.connectionState.phase == .ready }
        transport.emit(.physicalInput(physicalInput(.key3Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key3Up, sampleMilliseconds: 2)), generation: generation1)
        try await eventually {
            physicalControlEvents == [.dismissSelected]
        }

        await coordinator.stop()
        coordinator.start()
        try await eventually { transport.startCallCount == 2 }
        let generation2 = EndpointBindingGeneration(rawValue: 2)
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation2
        ))
        try await eventually { coordinator.connectionState.phase == .ready }
        transport.emit(.physicalInput(physicalInput(.key3Down, sequence: 3, sampleMilliseconds: 3)), generation: generation2)
        transport.emit(.physicalInput(physicalInput(.key3Up, sequence: 4, sampleMilliseconds: 4)), generation: generation2)
        try await eventually {
            physicalControlEvents == [.dismissSelected, .dismissSelected]
        }

        await coordinator.stop()
    }

    @Test
    func disconnectBoundaryCancelsHeldGesturesAndRejectsOldRelease() async throws {
        let transport = EndpointTransportDouble()
        var stops = 0
        var events: [PhysicalControlEventKind] = []
        let coordinator = makeDisplayCoordinator(
            transport: transport, store: DeviceEndpointStore(),
            physicalControlEventHandler: { events.append($0) },
            undoCurrentInputHandler: { stops += 1 }
        )
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: generation
        ))
        try await eventually { coordinator.connectionState.phase == .ready }
        transport.emit(.physicalInput(physicalInput(.key3Down)), generation: generation)
        transport.emit(.physicalInput(physicalInput(.key2Down)), generation: generation)
        try await eventually { events == [.pressSecondary] }
        transport.emit(ScreenConnectionState(phase: .disconnected, bindingGeneration: generation))
        try await eventually { coordinator.connectionState.phase == .disconnected }
        // wait-exempt: a quiet period: the keys held across the disconnect raise no event for 1100 ms, past the gesture timers.
        for _ in 0..<110 where stops == 0 && events == [.pressSecondary] {
            try await Task.sleep(for: .milliseconds(10))
        }
        #expect(stops == 0)
        #expect(events == [.pressSecondary])
        await coordinator.stop()

        // Keys held during a disconnect are not replayed; a release from the old generation cannot end the key after reconnecting either.
        let replayTransport = EndpointTransportDouble()
        var replayEvents: [PhysicalControlEventKind] = []
        let replayCoordinator = makeDisplayCoordinator(
            transport: replayTransport, store: DeviceEndpointStore(),
            physicalControlEventHandler: { replayEvents.append($0) },
            newConversationChordHandler: { _ in })
        replayCoordinator.start()
        try await eventually { replayTransport.startCallCount == 1 }
        let oldGeneration = EndpointBindingGeneration(rawValue: 1)
        let newGeneration = EndpointBindingGeneration(rawValue: 2)
        replayTransport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: oldGeneration
        ))
        try await eventually { replayCoordinator.connectionState.phase == .ready }
        replayTransport.emit(.physicalInput(physicalInput(.key2Down)), generation: oldGeneration)
        // wait-exempt: a quiet period: a held key raises no event for 50 ms.
        for _ in 0..<50 where replayEvents.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        #expect(replayEvents.isEmpty)
        replayTransport.emit(ScreenConnectionState(phase: .disconnected, bindingGeneration: oldGeneration))
        try await eventually { replayCoordinator.connectionState.phase == .disconnected }
        replayTransport.emit(.physicalInput(physicalInput(.key2Up)), generation: oldGeneration)
        replayTransport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: newGeneration
        ))
        try await eventually { replayCoordinator.connectionState.bindingGeneration == newGeneration }
        replayTransport.emit(.physicalInput(physicalInput(.key2Up)), generation: oldGeneration)
        replayTransport.emit(.physicalInput(physicalInput(.key2Up)), generation: newGeneration)
        // wait-exempt: a quiet period: the releases raise no event for 50 ms.
        for _ in 0..<50 where replayEvents.isEmpty { try await Task.sleep(for: .milliseconds(1)) }
        #expect(replayEvents.isEmpty)
        replayTransport.emit(.physicalInput(physicalInput(.key2Down, sequence: 3)), generation: newGeneration)
        replayTransport.emit(.physicalInput(physicalInput(.key2Up, sequence: 4)), generation: newGeneration)
        try await eventually { replayEvents == [.pressSecondary] }
        await replayCoordinator.stop()
        #expect(replayEvents == [.pressSecondary])
    }

    @Test
    func physicalInputDeduplicatesRetriesAllowsRecoveryRepressAndReleasesAcrossGenerationChange() async throws {
        let transport = EndpointTransportDouble()
        let store = DeviceEndpointStore()
        var physicalControlEvents: [PhysicalControlEventKind] = []
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: store,
            physicalControlEventHandler: { physicalControlEvents.append($0) }
        )

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation1 = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation1
        ))
        try await eventually { coordinator.connectionState.phase == .ready }

        transport.emit(.physicalInput(physicalInput(.key1Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key1Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key2Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key2Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key2Up)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key3Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key3Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key3Up)), generation: generation1)
        try await eventually {
            physicalControlEvents == [.pushToTalkPressed, .pressSecondary, .dismissSelected]
        }

        transport.emit(
            .physicalInput(physicalInput(
                .key1Down,
                sequence: 2,
                sampleMilliseconds: 2
            )),
            generation: generation1
        )
        try await eventually {
            physicalControlEvents == [.pushToTalkPressed, .pressSecondary, .dismissSelected, .pushToTalkPressed]
        }

        let generation2 = EndpointBindingGeneration(rawValue: 2)
        transport.emit(ScreenConnectionState(
            phase: .connecting,
            bindingGeneration: generation2
        ))
        try await eventually {
            physicalControlEvents == [
                .pushToTalkPressed,
                .pressSecondary,
                .dismissSelected,
                .pushToTalkPressed,
                .pushToTalkReleased,
            ]
        }

        transport.emit(.physicalInput(physicalInput(.key1Down)), generation: generation1)
        transport.emit(.physicalInput(physicalInput(.key1Up)), generation: generation1)
        #expect(physicalControlEvents == [
            .pushToTalkPressed,
            .pressSecondary,
            .dismissSelected,
            .pushToTalkPressed,
            .pushToTalkReleased,
        ])

        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation2
        ))
        try await eventually { coordinator.connectionState.phase == .ready }
        transport.emit(.physicalInput(physicalInput(.key1Up)), generation: generation2)
        transport.emit(.physicalInput(physicalInput(.key1Down)), generation: generation2)
        transport.emit(.physicalInput(physicalInput(.key1Up)), generation: generation2)
        try await eventually {
            physicalControlEvents == [
                .pushToTalkPressed,
                .pressSecondary,
                .dismissSelected,
                .pushToTalkPressed,
                .pushToTalkReleased,
                .pushToTalkPressed,
                .pushToTalkReleased,
            ]
        }

        await coordinator.stop()
    }

    @Test
    func disconnectRejectsLateReadyFromTheClosedBinding() throws {
        let store = DeviceEndpointStore()
        let screenID = DeviceEndpointStore.primaryScreenEndpointID
        let generation = EndpointBindingGeneration(rawValue: 1)
        let readyState = ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation
        )

        store.ingestScreenConnectionState(readyState)
        store.ingestScreenConnectionState(ScreenConnectionState(
            phase: .disconnected,
            bindingGeneration: generation
        ))
        let disconnected = try #require(store.snapshot[screenID])
        store.ingestScreenConnectionState(readyState)

        #expect(store.snapshot[screenID] == disconnected)
    }

    @Test
    func staleGenerationCannotReplaceCurrentCoordinatorState() async throws {
        let store = DeviceEndpointStore()
        let currentGeneration = EndpointBindingGeneration(rawValue: 2)
        let transport = EndpointTransportDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let coordinator = makeDisplayCoordinator(transport: transport, store: store, publisher: publisher)

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: currentGeneration
        ))
        try await eventually { publisher.publishCallCount == 1 }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence != nil }
        let publishesBeforeStaleStates = publisher.publishCallCount

        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: EndpointBindingGeneration(rawValue: 1)
        ))
        transport.emit(ScreenConnectionState(
            phase: .degraded,
            bindingGeneration: EndpointBindingGeneration(rawValue: 1),
            reason: "late degraded"
        ))
        transport.emit(ScreenConnectionState(
            phase: .disconnected,
            bindingGeneration: EndpointBindingGeneration(rawValue: 1),
            reason: "late disconnected"
        ))
        // wait-exempt: a quiet period: stale-generation states do not change coordinator state for 100 ms.
        for _ in 0..<100 where coordinator.connectionState.phase == .ready && publisher.publishCallCount == publishesBeforeStaleStates {
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(coordinator.connectionState.phase == .ready)
        #expect(coordinator.connectionState.bindingGeneration == currentGeneration)
        #expect(coordinator.displayState.connection.phase == .ready)
        #expect(coordinator.displayState.connection.hostConnected)
        #expect(store.snapshot[DeviceEndpointStore.primaryScreenEndpointID]?.status == .ready)
        #expect(store.snapshot[DeviceEndpointStore.primaryScreenEndpointID]?.bindingGeneration == currentGeneration)
        #expect(publisher.publishCallCount == publishesBeforeStaleStates)

        // The observation port does not expose the old generation's capability surface: a stale ready is rejected, and the current endpoint is still in the connecting state.
        let observed = DeviceEndpointStore()
        let observation: any DeviceEndpointSource = observed
        let firstGeneration = EndpointBindingGeneration(rawValue: 1)
        observed.ingestScreenConnectionState(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: firstGeneration
        ))
        observed.ingestScreenConnectionState(ScreenConnectionState(
            phase: .connecting,
            bindingGeneration: firstGeneration.advanced()
        ))
        let ingestion = observed.ingestScreenConnectionState(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: firstGeneration
        ))
        let endpoint = try #require(observation.endpointRegistry[DeviceEndpointStore.primaryScreenEndpointID])
        #expect(!ingestion.accepted)
        #expect(ingestion.currentBindingGeneration == firstGeneration.advanced())
        #expect(ingestion.currentEndpoint == endpoint)
        #expect(endpoint.bindingGeneration == firstGeneration.advanced())
        #expect(endpoint.status == .connecting)
    }

    @Test
    func queuedOldGenerationInboundCannotPolluteNewReadyBinding() async throws {
        let transport = EndpointTransportDouble()
        let coordinator = makeDisplayCoordinator(transport: transport, store: DeviceEndpointStore())
        let firstGeneration = EndpointBindingGeneration(rawValue: 1)
        let secondGeneration = firstGeneration.advanced()

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: firstGeneration
        ))
        try await eventually { coordinator.connectionState.bindingGeneration == firstGeneration }

        transport.queueInbound(.navigationState(DisplayNavigationState(
            page: .detail, detailTaskID: 7, viewedSnapshotNumber: 1
        )), generation: firstGeneration)

        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: secondGeneration
        ))
        try await eventually { coordinator.connectionState.bindingGeneration == secondGeneration }
        transport.flushQueuedInbound()
        // wait-exempt: a quiet period: queued old-generation inbound does not set navigationState for 100 ms.
        for _ in 0..<100 where coordinator.navigationState == nil {
            try await Task.sleep(for: .milliseconds(1))
        }

        #expect(coordinator.navigationState == nil)
        #expect(coordinator.displayState.connection.phase == .ready)
        #expect(coordinator.displayState.connection.hostConnected)

        let currentNavigation = DisplayNavigationState(page: .list)
        transport.emit(.navigationState(currentNavigation), generation: secondGeneration)
        try await eventually { coordinator.navigationState == currentNavigation }
    }
    @Test(arguments: [VoiceRoutingPolicy.focusedInput, .presentedDetail])
    func voicePolicyDoesNotChangeDetailObservation(_ policy: VoiceRoutingPolicy) async throws {
        let transport = EndpointTransportDouble()
        let publisher = EndpointProjectionPublisherDouble()
        var routes: [VoiceTarget] = []
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            publisher: publisher,
            voiceInputHandler: { _, target in routes.append(target) },
            voiceRoutingPolicy: policy
        )
        let generation = EndpointBindingGeneration(rawValue: 1)
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation
        ))
        try await eventually { coordinator.connectionState.phase == .ready }
        let navigation = DisplayNavigationState(
            page: .detail, detailTaskID: 101, viewedSnapshotNumber: 41)
        transport.emit(.navigationState(navigation), generation: generation)
        try await eventually { coordinator.navigationState == navigation }
        // Targeted press while parked on this task detail: dictation belongs to this task.
        transport.emit(.physicalInput(ScreenInputEvent(
            kind: .key1Down, sequence: 7, sampleMilliseconds: 1100,
            target: USBInputReport.Target(taskID: 101, snapshotNumber: 41)
        )), generation: generation)
        try await eventually { routes.count == 1 }
        #expect(routes == [policy == .focusedInput ? .focusedInput : .unresolvedDetail])
        #expect(coordinator.navigationState == navigation)
        await coordinator.stop()
    }
    @Test
    func agentObservationReachesProductionProjectionWithoutLosingTaskBoard() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            publisher: publisher,
            taskObservation: observation
        )
        let generatedAt = Date(timeIntervalSince1970: 1_785_000_000)
        let older = taskPresence(
            sessionKey: "older",
            title: "Older task",
            lastActivityAt: generatedAt.addingTimeInterval(-10)
        )
        let newer = taskPresence(
            sessionKey: "newer",
            title: "Newer task",
            lastActivityAt: generatedAt
        )

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: EndpointBindingGeneration(rawValue: 1)
        ))
        observation.emit(AgentMonitorSnapshot(presences: [
            older.id: older,
            newer.id: newer,
        ]))

        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.count == 2 }
        let published = try #require(publisher.lastSnapshot)
        #expect(published.mode == .multiTaskBoard)
        #expect(published.taskBoard?.cards.map(\.title) == ["Newer task", "Older task"])
        #expect(published.taskBoard?.selectedCardID == published.taskBoard?.cards.first?.id)
        #expect(published.taskBoard?.tokenMetrics != nil)
        #expect(published.tokenMetrics == published.taskBoard?.tokenMetrics)
    }
    @Test
    func returningFromScreenDetailRestoresTheApplicationCapturedBeforeHandoff() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let jumpPort = SuspendedJumpPortDouble()
        let focus = ExternalApplicationFocusDouble(capturedProcessIdentifier: 42)
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            publisher: publisher,
            taskObservation: observation,
            externalAppFocus: focus,
            jumpPort: jumpPort
        )
        let anchor = JumpAnchor.application(.codexThread(id: "thread-return"))
        let presence = taskPresence(
            sessionKey: "handoff-return",
            title: "Open and return",
            lastActivityAt: Date(),
            jumpAnchor: anchor
        )

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [presence.id: presence]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.count == 1 }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let published = try #require(publisher.lastSnapshot)
        let cardID = try #require(published.taskBoard?.cards.first?.id)
        let taskID = TaskCardInteractionIdentifiers.taskID(for: cardID)

        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .openHostSession,
            taskID: taskID,
            snapshotSequence: published.sequence
        )), generation: generation)
        try await eventually { jumpPort.openedAnchors == [anchor] }
        #expect(focus.capturedAnchors == [anchor])

        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .returnHostSession,
            taskID: taskID,
            snapshotSequence: published.sequence
        )), generation: generation)
        // wait-exempt: a quiet period: focus is not restored while the jump is still in flight for 30 ms.
        for _ in 0..<30 where focus.activatedProcessIdentifiers.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(focus.activatedProcessIdentifiers.isEmpty)

        jumpPort.complete()
        try await eventually { focus.activatedProcessIdentifiers == [42] }

        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .returnHostSession,
            taskID: taskID,
            snapshotSequence: published.sequence
        )), generation: generation)
        // wait-exempt: a quiet period: a duplicate return does not restore focus again for 30 ms.
        for _ in 0..<30 where focus.activatedProcessIdentifiers == [42] {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(focus.activatedProcessIdentifiers == [42])
    }

    @Test(arguments: [false, true])
    func hostScrollWaitsForJumpSuccessAndStopsWhenScreenReturns(navigationFirst: Bool) async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let jumpPort = SuspendedJumpPortDouble()
        let focus = ExternalApplicationFocusDouble(capturedProcessIdentifier: 42)
        let scroll = EndpointScrollDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            publisher: publisher,
            taskObservation: observation,
            externalAppFocus: focus,
            jumpPort: jumpPort,
            hostScrollPort: scroll
        )
        let anchor = JumpAnchor.application(.codexThread(id: "thread-return"))
        let presence = taskPresence(
            sessionKey: "handoff-return",
            title: "Open and return",
            lastActivityAt: Date(),
            jumpAnchor: anchor
        )

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [presence.id: presence]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.count == 1 }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let published = try #require(publisher.lastSnapshot)
        let cardID = try #require(published.taskBoard?.cards.first?.id)
        let taskID = TaskCardInteractionIdentifiers.taskID(for: cardID)

        let detailNavigation = DisplayNavigationState(
            page: .detail, detailTaskID: taskID, viewedSnapshotNumber: published.sequence)
        let scrolling = HostScrollDirective(
            direction: .down,
            target: USBInputReport.Target(taskID: taskID, snapshotNumber: published.sequence))
        transport.emit(.navigationState(detailNavigation), generation: generation)
        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .openHostSession,
            taskID: taskID,
            snapshotSequence: published.sequence
        )), generation: generation)
        try await eventually { jumpPort.openedAnchors == [anchor] }
        #expect(focus.capturedAnchors == [anchor])

        transport.emit(.hostScroll(scrolling), generation: generation)
        // wait-exempt: a quiet period: scroll does not move before the jump completes for 40 ms.
        for _ in 0..<40 where scroll.pixels.isEmpty && scroll.preparations == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(scroll.pixels.isEmpty)
        #expect(scroll.preparations == 0)
        jumpPort.complete()
        try await eventually { !scroll.pixels.isEmpty }
        if navigationFirst {
            let resets = scroll.resets
            transport.emit(.navigationState(DisplayNavigationState(page: .list)), generation: generation)
            try await eventually { scroll.resets > resets }
            let count = scroll.pixels.count
            // After leaving the detail, the scroll request of the same task has no takeover position and no longer scrolls.
            transport.emit(
                .hostScroll(HostScrollDirective(direction: .up, target: scrolling.target)),
                generation: generation)
            // wait-exempt: a quiet period: scroll does not move after leaving detail for 40 ms.
            for _ in 0..<40 where scroll.pixels.count == count && focus.activatedProcessIdentifiers.isEmpty {
                try await Task.sleep(for: .milliseconds(1))
            }
            #expect(scroll.pixels.count == count)
            #expect(focus.activatedProcessIdentifiers.isEmpty)
        }
        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .returnHostSession, taskID: taskID, snapshotSequence: published.sequence
        )), generation: generation)
        try await eventually { focus.activatedProcessIdentifiers == [42] }
        let count = scroll.pixels.count
        // Returning to the local detail does not require a LIST observation.
        // A later DETAIL report must not restore the old host ownership.
        transport.emit(.navigationState(detailNavigation), generation: generation)
        transport.emit(.hostScroll(scrolling), generation: generation)
        // wait-exempt: a quiet period: a later detail report does not resume scrolling for 40 ms.
        for _ in 0..<40 where scroll.pixels.count == count {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(scroll.pixels.count == count)

        // A second explicit right swipe grants ownership only after its jump.
        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .openHostSession, taskID: taskID, snapshotSequence: published.sequence
        )), generation: generation)
        try await eventually { jumpPort.openedAnchors.count == 2 }
        transport.emit(
            .hostScroll(HostScrollDirective(direction: .up, target: scrolling.target)),
            generation: generation)
        // wait-exempt: a quiet period: scroll waits for the second jump to complete for 40 ms.
        for _ in 0..<40 where scroll.pixels.count == count {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(scroll.pixels.count == count)
        jumpPort.complete()
        try await eventually { scroll.pixels.count > count }
        #expect(scroll.pixels.last! < 0)
        await coordinator.stop()
    }

    @Test
    func aDeviceOpenIsAnsweredWithItsOutcomeAndOnlyItsOwnReturnEndsIt() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let jumpPort = SuspendedJumpPortDouble()
        let focus = ExternalApplicationFocusDouble(capturedProcessIdentifier: 42)
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            publisher: publisher,
            taskObservation: observation,
            externalAppFocus: focus,
            jumpPort: jumpPort
        )
        let anchor = JumpAnchor.application(.codexThread(id: "thread-outcome"))
        let presence = taskPresence(
            sessionKey: "handoff-outcome",
            title: "Open outcome",
            lastActivityAt: Date(),
            jumpAnchor: anchor
        )

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [presence.id: presence]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.count == 1 }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let published = try #require(publisher.lastSnapshot)
        let taskID = TaskCardInteractionIdentifiers.taskID(for: try #require(published.taskBoard?.cards.first?.id))
        func open(_ operation: UInt32, task: UInt64 = taskID, question: UInt64 = 0) -> ScreenInboundEvent {
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .openHostSession, taskID: task, snapshotSequence: published.sequence,
                waitingID: question, operationNumber: operation))
        }

        // Open a task that is not on the dashboard: admission fails, the failure is returned immediately, and no jump happens.
        transport.emit(open(6, task: taskID + 1), generation: generation)
        try await eventually { transport.userActionResults.count == 1 }
        #expect(transport.userActionResults.first == USBUserActionResult(
            kind: .openHostSession, operationNumber: 6, taskID: taskID + 1, outcome: .failed))
        #expect(jumpPort.openedAnchors.isEmpty)

        // The question number disagrees with the card the device sees: an explicit failure is returned and no jump happens.
        transport.emit(open(7, question: 55), generation: generation)
        try await eventually { transport.userActionResults.count == 2 }
        #expect(transport.userActionResults.last == USBUserActionResult(
            kind: .openHostSession, operationNumber: 7, taskID: taskID, outcome: .failed))

        // Regular open: success is returned only after the jump completes.
        transport.emit(open(8), generation: generation)
        try await eventually { jumpPort.openedAnchors == [anchor] }
        // wait-exempt: a quiet period: no open outcome is sent before the jump completes for 30 ms.
        for _ in 0..<30 where transport.userActionResults.count == 2 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(transport.userActionResults.count == 2)
        jumpPort.complete()
        try await eventually { transport.userActionResults.count == 3 }
        #expect(transport.userActionResults.last == USBUserActionResult(
            kind: .openHostSession, operationNumber: 8, taskID: taskID, outcome: .succeeded))

        // The return of a different open does not end this takeover; only the return of the same open restores the original app, and the return returns no result.
        func returned(_ operation: UInt32) -> ScreenInboundEvent {
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .returnHostSession, taskID: taskID, snapshotSequence: published.sequence,
                operationNumber: operation))
        }
        transport.emit(returned(7), generation: generation)
        // wait-exempt: a quiet period: a mismatched return does not restore focus for 30 ms.
        for _ in 0..<30 where focus.activatedProcessIdentifiers.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(focus.activatedProcessIdentifiers.isEmpty)
        transport.emit(returned(8), generation: generation)
        try await eventually { focus.activatedProcessIdentifiers == [42] }
        #expect(transport.userActionResults.count == 3)

        // Open the Mac input box of a specified question: the question number matches the card the device sees, and it likewise takes over and returns success.
        let cardQuestion = try #require(published.taskBoard?.cards.first?.interaction?.waitingID)
        transport.emit(open(9, question: cardQuestion), generation: generation)
        try await eventually { jumpPort.openedAnchors.count == 2 }
        jumpPort.complete()
        try await eventually { transport.userActionResults.count == 4 }
        #expect(transport.userActionResults.last == USBUserActionResult(
            kind: .openHostSession, operationNumber: 9, taskID: taskID, outcome: .succeeded))
        await coordinator.stop()
    }
    @Test
    func screenWaitingOptionAcceptsCurrentIdentityWithOlderSnapshotSequence() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let responsePort = QuestionResponsePortDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport,
            store: DeviceEndpointStore(),
            publisher: publisher,
            taskObservation: observation,
            questionResponsePort: responsePort
        )
        let original = writableQuestionPresence(sessionKey: "stale-screen-choice")
        let updated = writableQuestionPresence(
            sessionKey: "stale-screen-choice",
            optionLabels: ["Updated first", "Updated second"]
        )

        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready,
            deviceInfo: deviceInfo(),
            bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [original.id: original]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.first?.interaction != nil }
        let oldSnapshot = try #require(publisher.lastSnapshot)
        let oldInteraction = try #require(oldSnapshot.taskBoard?.cards.first?.interaction)

        observation.emit(AgentMonitorSnapshot(presences: [updated.id: updated]))
        try await eventually {
            publisher.lastSnapshot?.sequence != oldSnapshot.sequence
                && publisher.lastSnapshot?.taskBoard?.cards.first?.interaction?.options.last?.label
                    == "Updated second"
        }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let currentCard = try #require(publisher.lastSnapshot?.taskBoard?.cards.first)
        let currentInteraction = try #require(currentCard.interaction)
        let currentOption = try #require(currentInteraction.options.last)
        #expect(currentInteraction.waitingID == oldInteraction.waitingID)
        #expect(currentInteraction.options.map(\.id) == oldInteraction.options.map(\.id))
        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .submitWaitingOption,
            taskID: TaskCardInteractionIdentifiers.taskID(for: currentCard.id),
            snapshotSequence: oldSnapshot.sequence,
            waitingID: currentInteraction.waitingID,
            optionID: currentOption.id
        )), generation: generation)

        try await eventually { responsePort.submissions.count == 1 }
        let expectedOptionID = try #require(writableQuestionOptionID(for: updated, optionKey: "second"))
        #expect(responsePort.submissions.first?.requestID == updated.inputInbox.nextQuestion?.id)
        #expect(responsePort.submissions.first?.answers.first?.value == .singleChoice(
            optionID: expectedOptionID, freeformText: nil
        ))
        await coordinator.stop()
    }

    @Test(arguments: [false, true])
    func screenWaitingOptionRejectsReplacedQuestionOrOption(replaceQuestion: Bool) async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let responsePort = QuestionResponsePortDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport, store: DeviceEndpointStore(), publisher: publisher,
            taskObservation: observation, questionResponsePort: responsePort
        )
        let original = writableQuestionPresence(sessionKey: "replaced-screen-choice")
        let updated = writableQuestionPresence(
            sessionKey: "replaced-screen-choice",
            optionLabels: ["Updated first", "Updated second"],
            requestKey: replaceQuestion ? "replacement-question" : nil,
            optionKeys: replaceQuestion ? ["first", "second"] : ["updated-first", "updated-second"]
        )
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [original.id: original]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.first?.interaction != nil }
        let oldSnapshot = try #require(publisher.lastSnapshot)
        let oldCard = try #require(oldSnapshot.taskBoard?.cards.first)
        let oldInteraction = try #require(oldCard.interaction)
        let oldOption = try #require(oldInteraction.options.last)

        observation.emit(AgentMonitorSnapshot(presences: [updated.id: updated]))
        try await eventually {
            publisher.lastSnapshot?.sequence != oldSnapshot.sequence
                && publisher.lastSnapshot?.taskBoard?.cards.first?.interaction?.options.last?.label
                    == "Updated second"
        }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let currentSnapshot = try #require(publisher.lastSnapshot)
        let currentCard = try #require(currentSnapshot.taskBoard?.cards.first)
        let currentInteraction = try #require(currentCard.interaction)
        let currentOption = try #require(currentInteraction.options.last)
        #expect(currentCard.id == oldCard.id)
        #expect((currentInteraction.waitingID != oldInteraction.waitingID) == replaceQuestion)
        #expect(currentOption.id != oldOption.id)

        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .submitWaitingOption,
            taskID: TaskCardInteractionIdentifiers.taskID(for: currentCard.id),
            snapshotSequence: currentSnapshot.sequence,
            waitingID: oldInteraction.waitingID,
            optionID: oldOption.id
        )), generation: generation)
        // wait-exempt: a quiet period: replaced question or option produces no submission for 30 ms.
        for _ in 0..<30 where responsePort.submissions.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(responsePort.submissions.isEmpty)

        transport.emit(.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .submitWaitingOption,
            taskID: TaskCardInteractionIdentifiers.taskID(for: currentCard.id),
            snapshotSequence: oldSnapshot.sequence,
            waitingID: currentInteraction.waitingID,
            optionID: currentOption.id
        )), generation: generation)
        try await eventually { responsePort.submissions.count == 1 }
        let expectedOptionID = try #require(writableQuestionOptionID(
            for: updated, optionKey: replaceQuestion ? "second" : "updated-second"
        ))
        #expect(responsePort.submissions.first?.requestID == updated.inputInbox.nextQuestion?.id)
        #expect(responsePort.submissions.first?.answers.first?.value == .singleChoice(
            optionID: expectedOptionID, freeformText: nil
        ))
        await coordinator.stop()
    }

    @Test
    func screenWaitingOptionRejectsPreviousGenerationWithCurrentIdentity() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let responsePort = QuestionResponsePortDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport, store: DeviceEndpointStore(), publisher: publisher,
            taskObservation: observation, questionResponsePort: responsePort
        )
        let presence = writableQuestionPresence(sessionKey: "previous-generation-choice")
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let oldGeneration = EndpointBindingGeneration(rawValue: 1)
        let currentGeneration = EndpointBindingGeneration(rawValue: 2)
        transport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: oldGeneration
        ))
        observation.emit(AgentMonitorSnapshot(presences: [presence.id: presence]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.first?.interaction != nil }
        let oldSequence = try #require(publisher.lastSnapshot?.sequence)
        transport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: currentGeneration
        ))
        try await eventually {
            publisher.lastSnapshot?.sequence != oldSequence
                && publisher.lastSnapshot?.taskBoard?.cards.first?.interaction != nil
        }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let currentSnapshot = try #require(publisher.lastSnapshot)
        let currentCard = try #require(currentSnapshot.taskBoard?.cards.first)
        let currentInteraction = try #require(currentCard.interaction)
        let currentOption = try #require(currentInteraction.options.last)
        let action = ScreenSemanticInteractionAction(
            kind: .submitWaitingOption,
            taskID: TaskCardInteractionIdentifiers.taskID(for: currentCard.id),
            snapshotSequence: currentSnapshot.sequence,
            waitingID: currentInteraction.waitingID,
            optionID: currentOption.id
        )
        transport.emit(.semanticInteraction(action), generation: oldGeneration)
        // wait-exempt: a quiet period: previous-generation option submit produces no submission for 30 ms.
        for _ in 0..<30 where responsePort.submissions.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(responsePort.submissions.isEmpty)
        transport.emit(.semanticInteraction(action), generation: currentGeneration)
        try await eventually { responsePort.submissions.count == 1 }
        let expectedOptionID = try #require(writableQuestionOptionID(for: presence, optionKey: "second"))
        #expect(responsePort.submissions.first?.answers.first?.value == .singleChoice(
            optionID: expectedOptionID, freeformText: nil
        ))
        await coordinator.stop()
    }
    @Test
    func deviceBitmapSubmitAnswersThePublishedOptionsAndReportsExplicitFailures() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let responsePort = QuestionResponsePortDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport, store: DeviceEndpointStore(), publisher: publisher,
            taskObservation: observation, questionResponsePort: responsePort
        )
        let presence = writableQuestionPresence(sessionKey: "bitmap-choice", includesCustom: true)
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [presence.id: presence]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.first?.interaction != nil }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let published = try #require(publisher.lastSnapshot)
        let card = try #require(published.taskBoard?.cards.first)
        let interaction = try #require(card.interaction)
        let taskID = TaskCardInteractionIdentifiers.taskID(for: card.id)
        func submit(_ operation: UInt32, choices: UInt8, round: UInt32? = nil) -> ScreenInboundEvent {
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .submitWaitingOption, taskID: taskID, snapshotSequence: published.sequence,
                waitingID: interaction.waitingID, choices: choices,
                dictationRound: round, operationNumber: operation))
        }

        // Upstream writeback fails: the whole draft is kept and the device receives result 0.
        responsePort.failNext = true
        transport.emit(submit(3, choices: 0x02), generation: generation)
        try await eventually { transport.userActionResults.count == 1 }
        #expect(transport.userActionResults.last == USBUserActionResult(
            kind: .submitWaitingOption, operationNumber: 3, taskID: taskID, outcome: .failed))

        // Other was chosen but there is no usable dictation round: the device receives result 2 and stays on this question.
        transport.emit(submit(4, choices: 0x04, round: 19), generation: generation)
        try await eventually { transport.userActionResults.count == 2 }
        #expect(transport.userActionResults.last == USBUserActionResult(
            kind: .submitWaitingOption, operationNumber: 4, taskID: taskID, outcome: .staleDictationRound))

        // The second bit of the bitmap corresponds to the second published option; after a successful submit no result is returned.
        transport.emit(submit(5, choices: 0x02), generation: generation)
        try await eventually { responsePort.submissions.count == 2 }
        let expectedOptionID = try #require(writableQuestionOptionID(for: presence, optionKey: "second"))
        #expect(responsePort.submissions.last?.answers.first?.value == .singleChoice(
            optionID: expectedOptionID, freeformText: nil))
        // wait-exempt: a quiet period: a successful submit sends no user action result for 30 ms.
        for _ in 0..<30 where transport.userActionResults.count == 2 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(transport.userActionResults.count == 2)
        await coordinator.stop()
    }

    @Test
    func screenOtherRoundConfirmsTheStartAndWritesBackTheFinalText() async throws {
        let transport = EndpointTransportDouble()
        let observation = AgentMonitorSnapshotObservationDouble()
        let publisher = EndpointProjectionPublisherDouble()
        let dictation = ScreenOtherDictationDouble()
        let coordinator = makeDisplayCoordinator(
            transport: transport, store: DeviceEndpointStore(), publisher: publisher,
            taskObservation: observation, screenOtherDictation: dictation
        )
        let presence = writableQuestionPresence(sessionKey: "other-round", includesCustom: true)
        coordinator.start()
        try await eventually { transport.startCallCount == 1 }
        let generation = EndpointBindingGeneration(rawValue: 1)
        transport.emit(ScreenConnectionState(
            phase: .ready, deviceInfo: deviceInfo(), bindingGeneration: generation
        ))
        observation.emit(AgentMonitorSnapshot(presences: [presence.id: presence]))
        try await eventually { publisher.lastSnapshot?.taskBoard?.cards.first?.interaction != nil }
        publisher.commitLatest()
        try await eventually { coordinator.lastAppliedSequence == publisher.lastSnapshot?.sequence }
        let published = try #require(publisher.lastSnapshot)
        let card = try #require(published.taskBoard?.cards.first)
        let interaction = try #require(card.interaction)
        let otherOption = try #require(interaction.options.last)
        #expect(otherOption.kind == .other)
        let candidate = USBInputReport.OtherCandidate(
            waitingID: interaction.waitingID, optionID: otherOption.id, round: 3)

        // The candidate is not on a published question: no round is opened and no result is written.
        coordinator.beginScreenOtherDictation(USBInputReport.OtherCandidate(
            waitingID: interaction.waitingID &+ 1, optionID: otherOption.id, round: 9))
        // wait-exempt: a quiet period: a rejected candidate opens no round and writes no result for 30 ms.
        for _ in 0..<30 where dictation.starts == 0 && transport.otherDictationResults.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(dictation.starts == 0)
        #expect(transport.otherDictationResults.isEmpty)

        // The round-open confirmation is written first.
        coordinator.beginScreenOtherDictation(candidate)
        try await eventually { transport.otherDictationResults.count == 1 }
        #expect(transport.otherDictationResults.first?.status == .captureStarted)
        #expect(dictation.starts == 1)

        // The final state fills back the original text and writes status 1.
        dictation.finish(VoiceSessionCompletion(
            kind: .deliveredToScreen(result: VoiceTranscriptResult(original: "\u{79BB}\u{7EBF}", polished: "\u{79BB}\u{7EBF}")), // "offline" in Chinese
            startedAt: Date(), sessionDuration: 1, audio: nil))
        try await eventually { transport.otherDictationResults.count == 2 }
        #expect(transport.otherDictationResults.last?.status == .finalText)
        #expect(transport.otherDictationResults.last?.text == "\u{79BB}\u{7EBF}") // "offline" in Chinese

        // Cancel after opening a new round: write status 0.
        coordinator.beginScreenOtherDictation(candidate)
        try await eventually { dictation.starts == 2 }
        dictation.finish(VoiceSessionCompletion(
            kind: .cancelled, startedAt: Date(), sessionDuration: 1, audio: nil))
        try await eventually { transport.otherDictationResults.count == 4 }
        #expect(transport.otherDictationResults.last?.status == .failed)

        // When a recording already exists this press only stops the old recording: the new candidate is not confirmed.
        dictation.nextStart = .stoppedPrevious
        coordinator.beginScreenOtherDictation(candidate)
        // wait-exempt: a quiet period: stopping the previous recording confirms no new candidate for 30 ms.
        for _ in 0..<30 where transport.otherDictationResults.count == 4 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(dictation.starts == 3)
        #expect(transport.otherDictationResults.count == 4)
        await coordinator.stop()
    }

    @Test
    func everyInboundEventUsesTheSameGenerationGate() {
        let generation = EndpointBindingGeneration(rawValue: 2)
        let policy = DeviceEndpointPolicy(
            registry: DeviceEndpointRegistry(endpoints: [
                DeviceEndpointStore.primaryScreenEndpointID: DeviceEndpointSnapshot(
                    descriptor: EndpointDescriptor(
                        logicalEndpointID: DeviceEndpointStore.primaryScreenEndpointID,
                        role: .screen
                    ),
                    bindingGeneration: generation,
                    status: .ready
                )
            ]),
            expectedBindingGeneration: generation
        )
        let events: [ScreenInboundEvent] = [
            .navigationState(DisplayNavigationState(page: .list)),
            .physicalInput(physicalInput(.key2Down)),
            .physicalInput(physicalInput(.key2Up)),
            .joystickDirection(ScreenJoystickChange(direction: .up, sampleMilliseconds: 1)),
            .hostScroll(HostScrollDirective(direction: .down, target: nil)),
            .inputStateInvalidated,
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .openHostSession, taskID: 1, snapshotSequence: 1
            )),
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .submitWaitingOption, taskID: 1, snapshotSequence: 1,
                waitingID: 1, optionID: 1
            )),
        ]

        for event in events {
            #expect(DisplayCoordinator.acceptsInboundObservation(
                ScreenInboundObservation(event: event, bindingGeneration: generation),
                policy: policy
            ))
            #expect(!DisplayCoordinator.acceptsInboundObservation(
                ScreenInboundObservation(
                    event: event,
                    bindingGeneration: EndpointBindingGeneration(rawValue: 1)
                ),
                policy: policy
            ))
        }

        // When the endpoint is disconnected / failed, the whole batch of events is rejected, even if the generation matches.
        for status in [DeviceEndpointStatus.disconnected, .failed] {
            let unavailable = DeviceEndpointPolicy(
                registry: DeviceEndpointRegistry(endpoints: [
                    DeviceEndpointStore.primaryScreenEndpointID: DeviceEndpointSnapshot(
                        descriptor: EndpointDescriptor(
                            logicalEndpointID: DeviceEndpointStore.primaryScreenEndpointID, role: .screen
                        ), bindingGeneration: generation, status: status
                    )
                ]), expectedBindingGeneration: generation
            )
            for event in events {
                #expect(!DisplayCoordinator.acceptsInboundObservation(
                    ScreenInboundObservation(event: event, bindingGeneration: generation),
                    policy: unavailable
                ))
            }
        }
    }

    private func deviceInfo() -> ScreenDeviceInfo {
        ScreenDeviceInfo(
            deviceID: "SlashVibe-P4",
            firmwareVersion: "1.2.3",
            protocolVersion: 4,
            screenWidth: 480,
            screenHeight: 360,
            transportKind: .cdc,
            supportsInputReturn: true,
            supportsSemanticInteraction: true
        )
    }

    private func makeDisplayCoordinator(
        transport: any ScreenRuntimeTransport,
        store: DeviceEndpointStore,
        publisher: (any DisplayProjectionPort)? = nil,
        taskObservation: (any AgentMonitorSnapshotSource)? = nil,
        questionResponsePort: (any AgentMonitorQuestionPort)? = nil,
        physicalControlEventHandler: @escaping @MainActor (PhysicalControlEventKind) -> Void = { _ in },
        newConversationChordHandler: (@MainActor (Bool) -> Void)? = nil,
        undoCurrentInputHandler: @escaping @MainActor () -> Void = {},
        voiceInputHandler: (@MainActor (PhysicalControlEventKind, VoiceTarget) -> Void)? = nil,
        screenOtherDictation: (any DisplayOtherDictationPort)? = nil,
        voiceRoutingPolicy: VoiceRoutingPolicy = .presentedDetail,
        externalAppFocus: (any HostApplicationFocusPort)? = nil,
        jumpPort: (any JumpAnchorExecutionPort)? = nil,
        hostScrollPort: (any HostConversationScrollPort)? = nil,
        sleepClock: any SleepClock = ImmediateSleepClock(),
        snapshotRebuildMinimumInterval: TimeInterval = 0.5
    ) -> DisplayCoordinator {
        DisplayCoordinator(
            voiceCoordinator: makeTestVoiceCoordinator(
                usageStats: TestUsageStatsStore(),
                sleepClock: ImmediateSleepClock()
            ),
            taskObservation: taskObservation,
            questionResponsePort: questionResponsePort,
            displayBuilder: DefaultDisplaySnapshotBuilder(),
            transport: transport,
            projectionPublisher: publisher ?? EndpointProjectionPublisherDouble(),
            endpointStore: store,
            physicalControlEventHandler: physicalControlEventHandler,
            voiceInputHandler: voiceInputHandler.map { handler in
                let adapted: @MainActor (PhysicalControlEventKind, VoiceTarget, USBInputReport.OtherCandidate?) -> Void = {
                    kind, target, _ in handler(kind, target)
                }
                return adapted
            },
            screenOtherDictation: screenOtherDictation,
            voiceRoutingPolicy: voiceRoutingPolicy,
            newConversationChordHandler: newConversationChordHandler,
            undoCurrentInputHandler: undoCurrentInputHandler,
            sleepClock: sleepClock,
            snapshotRebuildMinimumInterval: snapshotRebuildMinimumInterval,
            externalAppFocus: externalAppFocus,
            jumpPort: jumpPort,
            hostScrollPort: hostScrollPort
        )
    }

    private func physicalInput(
        _ kind: ScreenPhysicalInputKind,
        sequence: UInt8 = 1,
        sampleMilliseconds: UInt32 = 1
    ) -> ScreenInputEvent {
        ScreenInputEvent(kind: kind, sequence: sequence, sampleMilliseconds: sampleMilliseconds)
    }

    private func taskPresence(
        sessionKey: String,
        title: String,
        lastActivityAt: Date,
        jumpAnchor: JumpAnchor? = nil
    ) -> AgentPresence {
        let sessionID = SessionID(product: .codex, productSessionID: sessionKey)
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-\(sessionKey)")
        let turn = Turn(
            id: turnID,
            startedAt: lastActivityAt.addingTimeInterval(-30),
            taskPrompt: title,
            state: .working(lastActivityAt: lastActivityAt)
        )
        return AgentPresence(
            session: SessionDescriptor(id: sessionID, title: title),
            turns: [turnID: turn],
            jumpAnchor: jumpAnchor
        )
    }

    private func writableQuestionPresence(
        sessionKey: String,
        optionLabels: [String] = ["First", "Second"],
        blocking: Bool = true,
        includesCustom: Bool = false,
        jumpAnchor: JumpAnchor? = nil,
        requestKey: String? = nil,
        optionKeys: [String] = ["first", "second"]
    ) -> AgentPresence {
        precondition(optionLabels.count == 2)
        precondition(optionKeys.count == 2)
        let sessionID = SessionID(product: .codex, productSessionID: sessionKey)
        let turnID = TurnID(sessionID: sessionID, turnKey: "turn-\(sessionKey)")
        let requestID = UserInputID(turnID: turnID, kind: .question, requestKey: requestKey ?? "question-\(sessionKey)")
        let questionID = QuestionID(requestID: requestID, questionKey: "choice")
        let question = QuestionItem(
            id: questionID,
            text: "Choose one",
            answerMode: .singleChoice(options: [
                QuestionOption(
                    id: QuestionOptionID(questionID: questionID, optionKey: optionKeys[0]),
                    label: optionLabels[0]
                ),
                QuestionOption(
                    id: QuestionOptionID(questionID: questionID, optionKey: optionKeys[1]),
                    label: optionLabels[1]
                ),
            ] + (includesCustom ? [QuestionOption(
                id: QuestionOptionID(questionID: questionID, optionKey: "custom"),
                label: "Other", allowsFreeform: true
            )] : []))
        )
        let request = QuestionRequest(
            id: requestID,
            requestedAt: Date(timeIntervalSince1970: 100),
            anchor: blocking ? .toolActivity(key: requestID.requestKey) : .assistantMessage(key: requestID.requestKey),
            responseCapability: .writeBack,
            prompt: QuestionPrompt(questions: [question])
        )
        return AgentPresence(
            session: SessionDescriptor(id: sessionID, title: "Question"),
            turns: [turnID: Turn(
                id: turnID,
                startedAt: Date(timeIntervalSince1970: 100),
                taskPrompt: "Question",
                activityLog: TurnActivityLog(
                    turnID: turnID,
                    activities: [.userInput(UserInputActivity(request: .question(request)))]
                ),
                state: .working(lastActivityAt: Date(timeIntervalSince1970: 100))
            )],
            jumpAnchor: jumpAnchor
        )
    }

    private func writableQuestionOptionID(
        for presence: AgentPresence,
        questionKey: String = "choice",
        optionKey: String
    ) -> QuestionOptionID? {
        guard let request = presence.inputInbox.nextQuestion,
              let question = request.prompt.questions.first(where: {
                  $0.id.questionKey == questionKey
              }) else { return nil }
        return QuestionOptionID(questionID: question.id, optionKey: optionKey)
    }

    private func eventually(
        sourceLocation: SourceLocation = #_sourceLocation,
        condition: @escaping @MainActor () async -> Bool
    ) async throws {
        await eventuallyHolds(sourceLocation: sourceLocation) {
            await condition()
        }
    }
}

private final class QuestionResponsePortDouble: AgentMonitorQuestionPort, @unchecked Sendable {
    private let lock = NSLock()
    private var storedSubmissions: [QuestionSubmission] = []

    var submissions: [QuestionSubmission] { lock.withLock { storedSubmissions } }
    /// The next commit throws after being recorded, simulating an upstream writeback failure.
    var failNext = false

    func submit(_ submission: QuestionSubmission) async throws {
        let shouldFail = lock.withLock {
            storedSubmissions.append(submission)
            defer { failNext = false }
            return failNext
        }
        if shouldFail { throw QuestionResponseFailure.unavailable }
    }
}

private enum QuestionResponseFailure: Error {
    case unavailable
}

@MainActor
private final class ScreenOtherDictationDouble: DisplayOtherDictationPort {
    private(set) var starts = 0
    var nextStart: ScreenOtherStart = .started
    private var completion: (@MainActor (VoiceSessionCompletion) -> Void)?

    func beginScreenOtherDictation(
        completion: @escaping @MainActor (VoiceSessionCompletion) -> Void
    ) throws(VoiceCaptureStartError) -> ScreenOtherStart {
        starts += 1
        guard nextStart == .started else {
            nextStart = .started
            return .stoppedPrevious
        }
        self.completion = completion
        return .started
    }

    func finish(_ completion: VoiceSessionCompletion) {
        self.completion?(completion)
    }
}

private final class EndpointTransportDouble: ScreenRuntimeTransport, @unchecked Sendable {
    var inboundEvents: AsyncStream<ScreenInboundObservation> {
        lock.withLock { inboundFanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(256)) }
    }
    var connectionStates: AsyncStream<ScreenConnectionState> {
        lock.withLock { connectionFanout.subscribeLocked(replay: [], bufferingPolicy: .bufferingNewest(32)) }
    }
    let supportsFragmentation = true
    let supportsBidirectionalEvents = true

    var startCallCount: Int { lock.withLock { storedStartCallCount } }
    var stopCallCount: Int { lock.withLock { storedStopCallCount } }
    var currentDeviceInfo: ScreenDeviceInfo? { lock.withLock { storedCurrentDeviceInfo } }
    var currentGeneration: EndpointBindingGeneration? { lock.withLock { storedCurrentGeneration } }
    var userActionResults: [USBUserActionResult] { lock.withLock { storedUserActionResults } }
    var otherDictationResults: [USBOtherDictationResult] { lock.withLock { storedOtherDictationResults } }

    private lazy var connectionFanout = StreamFanout<ScreenConnectionState>(lock: lock)
    private lazy var inboundFanout = StreamFanout<ScreenInboundObservation>(lock: lock)
    private let lock = NSLock()
    private var storedStartCallCount = 0
    private var storedStopCallCount = 0
    private var storedCurrentDeviceInfo: ScreenDeviceInfo?
    private var storedCurrentGeneration: EndpointBindingGeneration?
    private var storedUserActionResults: [USBUserActionResult] = []
    private var storedOtherDictationResults: [USBOtherDictationResult] = []
    private var queuedInbound: [ScreenInboundObservation] = []

    func start() async {
        lock.withLock { storedStartCallCount += 1 }
        lock.withLock { connectionFanout.publishLocked(ScreenConnectionState(phase: .discovering)) }
    }

    func stop() async {
        lock.withLock { storedStopCallCount += 1 }
    }

    func sendInputCommand(_ input: ScreenInputEventKind) async throws {}
    func sendUserActionResult(
        _ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        lock.withLock { storedUserActionResults.append(result) }
    }

    func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {
        lock.withLock { storedOtherDictationResults.append(result) }
    }

    func emit(_ state: ScreenConnectionState) {
        lock.withLock {
            if let generation = state.bindingGeneration,
               storedCurrentGeneration == nil || generation >= storedCurrentGeneration! {
                storedCurrentGeneration = generation
                storedCurrentDeviceInfo = state.deviceInfo ?? storedCurrentDeviceInfo
            }
        }
        lock.withLock { connectionFanout.publishLocked(state) }
    }

    func emit(
        _ event: ScreenInboundEvent,
        generation: EndpointBindingGeneration
    ) {
        lock.withLock { inboundFanout.publishLocked(ScreenInboundObservation(
            event: event, bindingGeneration: generation
        )) }
    }

    func queueInbound(
        _ event: ScreenInboundEvent,
        generation: EndpointBindingGeneration
    ) {
        lock.withLock {
            queuedInbound.append(ScreenInboundObservation(
                event: event,
                bindingGeneration: generation
            ))
        }
    }

    func flushQueuedInbound() {
        let observations = lock.withLock {
            let observations = queuedInbound
            queuedInbound.removeAll()
            return observations
        }
        lock.withLock { observations.forEach { inboundFanout.publishLocked($0) } }
    }
}

private final class SuspendedJumpPortDouble: JumpAnchorExecutionPort, @unchecked Sendable {
    var openedAnchors: [JumpAnchor] { lock.withLock { storedAnchors } }

    private let lock = NSLock()
    private var storedAnchors: [JumpAnchor] = []
    private var continuation: CheckedContinuation<Void, Never>?

    func open(_ anchor: JumpAnchor) async throws(JumpAnchorExecutionError) {
        lock.withLock { storedAnchors.append(anchor) }
        await withCheckedContinuation { continuation in
            lock.withLock { self.continuation = continuation }
        }
    }

    func complete() {
        let continuation = lock.withLock {
            let continuation = self.continuation
            self.continuation = nil
            return continuation
        }
        continuation?.resume()
    }
}

@MainActor
private final class ExternalApplicationFocusDouble: HostApplicationFocusPort {
    let capturedProcessIdentifier: pid_t?
    private(set) var capturedAnchors: [JumpAnchor] = []
    private(set) var activatedProcessIdentifiers: [pid_t] = []

    init(capturedProcessIdentifier: pid_t?) {
        self.capturedProcessIdentifier = capturedProcessIdentifier
    }

    func captureExternalProcessIdentifier(beforeOpening anchor: JumpAnchor) throws(HostApplicationFocusError) -> pid_t {
        capturedAnchors.append(anchor)
        guard let capturedProcessIdentifier else { throw .applicationUnavailable }
        return capturedProcessIdentifier
    }

    func activate(processIdentifier: pid_t) throws(HostApplicationFocusError) {
        activatedProcessIdentifiers.append(processIdentifier)
    }
}

private final class AgentMonitorSnapshotObservationDouble: AgentMonitorSnapshotSource, @unchecked Sendable {
    private let stream: AsyncStream<AgentMonitorSnapshot>
    private let continuation: AsyncStream<AgentMonitorSnapshot>.Continuation

    init() {
        var continuation: AsyncStream<AgentMonitorSnapshot>.Continuation?
        stream = AsyncStream { continuation = $0 }
        self.continuation = continuation!
    }

    func makeSnapshotStream() async -> AsyncStream<AgentMonitorSnapshot> { stream }
    func emit(_ snapshot: AgentMonitorSnapshot) { continuation.yield(snapshot) }
}

/// Records the published content; tests use `commitLatest` to let the device acknowledge the most recently published content.
private final class EndpointProjectionPublisherDouble: DisplayProjectionPort, @unchecked Sendable {
    private let lock = NSLock()
    private let commitContinuation: AsyncStream<DisplayProjectionCommit>.Continuation
    private var storedEnvelopes: [DisplayProjectionEnvelope] = []

    let commits: AsyncStream<DisplayProjectionCommit>

    init() {
        (commits, commitContinuation) = AsyncStream.makeStream(of: DisplayProjectionCommit.self)
    }

    var envelopes: [DisplayProjectionEnvelope] { lock.withLock { storedEnvelopes } }
    var publishCallCount: Int { envelopes.count }
    var lastEnvelope: DisplayProjectionEnvelope? { envelopes.last }
    var lastSnapshot: DisplaySnapshot? { lastEnvelope?.snapshot }

    func publish(_ envelope: DisplayProjectionEnvelope) async -> DisplayProjectionReceipt {
        lock.withLock {
            storedEnvelopes.append(envelope)
            return .submitted
        }
    }

    func commitLatest() {
        guard let envelope = envelopes.last else { return }
        commitContinuation.yield(.applied(sequence: envelope.snapshot.sequence, snapshot: envelope.snapshot))
    }
}

/// A diagnostic source with no input queue and no plugin input: it reports nothing, and requests leave no trace either.
private final class NoInputDiagnostics: ScreenInputDiagnosticsPort, DevicePluginInputSource,
    @unchecked Sendable {
    let inputDiagnostics = AsyncStream<ScreenDebugInputDiagnosticsObservation>.makeStream().stream
    let pluginInputEvents = AsyncStream<DevicePluginDisplayInputEvent>.makeStream().stream

    func requestInputDiagnostics() async throws {}
}

/// A stand-in for the simulated device endpoint: records the generation handed out by the arbiter, and uplink events are fed in by the test by generation.
private final class SimulatedEndpointStub: SimulatedEndpointLifecycle, @unchecked Sendable {
    private let lock = NSLock()
    private var storedGeneration: EndpointBindingGeneration?
    private let inbound = AsyncStream<ScreenInboundObservation>.makeStream()
    private let commitSource = AsyncStream<DisplayProjectionCommit>.makeStream()
    private let diagnostics = AsyncStream<ScreenDebugInputDiagnosticsObservation>.makeStream()
    private let pluginInput = AsyncStream<DevicePluginDisplayInputEvent>.makeStream()
    private let connectionHub = EndpointStreamFanout<ScreenConnectionState>()

    var bindingGeneration: EndpointBindingGeneration? { lock.withLock { storedGeneration } }
    var inboundEvents: AsyncStream<ScreenInboundObservation> { inbound.stream }
    var connectionStates: AsyncStream<ScreenConnectionState> {
        connectionHub.subscribe(.bufferingNewest(1))
    }
    var commits: AsyncStream<DisplayProjectionCommit> { commitSource.stream }
    var inputDiagnostics: AsyncStream<ScreenDebugInputDiagnosticsObservation> { diagnostics.stream }
    var pluginInputEvents: AsyncStream<DevicePluginDisplayInputEvent> { pluginInput.stream }
    let deviceInfo = ScreenDeviceInfo(
        deviceID: "SlashVibe-Simulator", firmwareVersion: "mirror", taskCapacity: 32, transportKind: .loopback,
        supportsInputReturn: true, supportsSemanticInteraction: true)
    let supportsFragmentation = false
    let supportsBidirectionalEvents = true

    func activate(bindingGeneration: EndpointBindingGeneration) async {
        lock.withLock { storedGeneration = bindingGeneration }
    }

    func deactivate() async {
        lock.withLock { storedGeneration = nil }
    }

    func emit(_ event: ScreenInboundEvent, generation: EndpointBindingGeneration) {
        inbound.continuation.yield(ScreenInboundObservation(event: event, bindingGeneration: generation))
    }

    func start() async {}
    func stop() async {}
    func sendInputCommand(_ input: ScreenInputEventKind) async throws {}
    func requestInputDiagnostics() async throws {}
    func sendUserActionResult(
        _ result: USBUserActionResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {}
    func sendOtherDictationResult(
        _ result: USBOtherDictationResult, expectedGeneration: EndpointBindingGeneration
    ) async throws {}
    func publish(_ envelope: DisplayProjectionEnvelope) async -> DisplayProjectionReceipt { .submitted }
}

@MainActor
private final class EndpointScrollDouble: HostConversationScrollPort {
    var preparations = 0
    var pixels: [Int] = []
    var resets = 0
    func prepare(for anchor: JumpAnchor) throws(HostConversationScrollError) { preparations += 1 }
    func scroll(pixels: Int) throws(HostConversationScrollError) { self.pixels.append(pixels) }
    func clearTarget() {}
    func resetTarget() { resets += 1 }
}

