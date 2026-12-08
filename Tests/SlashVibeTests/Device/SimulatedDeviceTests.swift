import Combine
import Foundation
@testable import SlashVibeApplication
import SlashVibeDeviceProtocols
import SlashVibeDomain
import SlashVibeInfrastructure
import Testing
@testable import SlashVibeApp

/// To the host the simulated device is a device: on takeover it is ready with a loopback endpoint, key presses and on-screen intents are upstream events,
/// and when a plugin is on the display surface keys and joystick go to the plugin; dashboard snapshots are fed through the transaction chain to the rendering library and a commit is reported, and the joystick's input queue
/// is reported on request. The test build has no firmware rendering library, so a stand-in is used.
@MainActor
@Suite
struct SimulatedDeviceTests {
    @Test
    func takesOverAndYieldsWithTheBindingGenerationTheArbiterHandedIt() async throws {
        let device = SimulatedDevice(renderer: MirrorRendererStub())
        let states = StreamCollector(device.connectionStates)
        let generation = EndpointBindingGeneration(rawValue: 7)

        await device.activate(bindingGeneration: generation)
        try #require(await eventuallyHolds { states.values.count == 1 })
        let ready = try #require(states.values.first)
        #expect(ready.phase == .ready && ready.bindingGeneration == generation)
        #expect(ready.deviceInfo?.transportKind == .loopback)

        await device.deactivate()
        await eventuallyHolds { states.values.count == 2 }
        #expect(states.values.last?.phase == .disconnected)
        #expect(states.values.last?.bindingGeneration == generation)
    }

    @Test(.bug(id: "simulated-screen-intent-compared-with-preview-sequence",
               "The simulated screen's intents are judged stale by the settings-page preview's dashboard sequence number, so opening a session, answering, and going back mostly fail"))
    func intentIsCurrentOnlyAgainstTheLastAcceptedTransaction() async throws {
        let renderer = MirrorRendererStub()
        let device = SimulatedDevice(renderer: renderer)
        let generation = EndpointBindingGeneration(rawValue: 1)
        let inbound = StreamCollector(device.inboundEvents)
        let commits = StreamCollector(device.commits)
        await device.activate(bindingGeneration: generation)

        // Report a commit after a publish is accepted: onboarding relies on it to confirm "the dashboard has been applied by the device".
        let first = await device.publish(envelope(sequence: 1, board: board(ordering: .freshness), generation: generation))
        #expect(first == .submitted)
        try #require(await eventuallyHolds { commits.values.count >= 1 })
        #expect(commits.values == [.applied(sequence: 1, snapshot: snapshot(sequence: 1, board: board(ordering: .freshness)))])

        // A firmware intent carries the transaction number it is based on.
        renderer.intent = openHostSession(taskID: 1007, snapshotSequence: 1)
        device.pollRenderer()

        let second = await device.publish(envelope(sequence: 2, board: board(ordering: .needsYouFirst), generation: generation))
        #expect(second == .submitted)
        try #require(await eventuallyHolds { commits.values.count == 2 })
        // An intent based on an old transaction is stale: the dashboard on screen changed, so it does not go upstream.
        renderer.intent = openHostSession(taskID: 1007, snapshotSequence: 1)
        device.pollRenderer()
        renderer.intent = openHostSession(taskID: 1008, snapshotSequence: 2)
        device.pollRenderer()

        await eventuallyHolds { semanticInteractions(inbound.values).count >= 2 }
        #expect(semanticInteractions(inbound.values).map(\.taskID) == [1007, 1008])
        #expect(semanticInteractions(inbound.values).map(\.snapshotSequence) == [1, 2])
    }

    @Test
    func aBuildWithoutTheRendererReportsThatTheScreenIsUnavailable() async throws {
        // The build has no firmware rendering library: the endpoint takes over as usual (input and plugin display work), there is just no screen to refresh.
        let device = SimulatedDevice(renderer: nil)
        let generation = EndpointBindingGeneration(rawValue: 1)
        await device.activate(bindingGeneration: generation)

        let receipt = await device.publish(envelope(sequence: 1, board: board(ordering: .default), generation: generation))

        #expect(receipt == .screenUnavailable)
        // A publish arriving after yielding belongs to the old binding.
        await device.deactivate()
        #expect(await device.publish(envelope(sequence: 2, board: board(ordering: .default), generation: generation))
                == .superseded)
    }

    // Contract pinned by docs/modules/Device/links/SV-cdc-display-downlink.md, “Snapshot downlink and acknowledgement”.
    @Test(.bug(id: "simulated-screen-rejects-extended-task-providers",
               "The bundled Screen renderer rejects the dashboard when a Grok Bot card uses the extended provider ID."))
    func grokCardUsesAProviderTheBundledRendererAccepts() async throws {
        let renderer = MirrorRendererStub()
        let device = SimulatedDevice(renderer: renderer)
        let generation = EndpointBindingGeneration(rawValue: 1)
        await device.activate(bindingGeneration: generation)

        let grokBoard = TaskBoardSnapshot(cards: [
            TaskCardSnapshot(id: "grok:session", providerCode: .grokBot, title: "Daily news",
                             boardState: .idle, progressText: ""),
        ])
        let receipt = await device.publish(envelope(sequence: 1, board: grokBoard, generation: generation))
        #expect(receipt == .submitted)

        let payload = try #require(renderer.lastSubmittedPayload)
        let firstOperation = payload.dropFirst(USBSnapshotTransaction.headerLength)
        #expect(firstOperation.first == USBSnapshotOperation.addTask.rawValue)
        let fields = firstOperation.dropFirst(5 + 12) // Operation header, task ID and revision.
        #expect(fields.prefix(4).elementsEqual([0x01, 0x01, 0x00, 0x03]))
    }

    @Test
    func joystickDirectionsAreReportedAsAcceptedInputsOnlyOnRequest() async throws {
        // Firmware action input: LEFT=1, RIGHT=2, UP=3, DOWN=4, STOP=6; the device reports only after receiving a request.
        let device = SimulatedDevice(renderer: MirrorRendererStub())
        let generation = EndpointBindingGeneration(rawValue: 7)
        let diagnostics = StreamCollector(device.inputDiagnostics)
        await device.activate(bindingGeneration: generation)

        device.sendJoystick(.right)
        device.sendJoystick(.center)
        // wait-exempt: a quiet period: joystick input emits no diagnostics report for 50 ms without a request.
        for _ in 0..<50 where diagnostics.values.isEmpty {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(diagnostics.values.isEmpty)

        try await device.requestInputDiagnostics()
        try #require(await eventuallyHolds { diagnostics.values.count == 1 })
        let report = try #require(diagnostics.values.first)
        #expect(report.bindingGeneration == generation)
        #expect(report.diagnostics.ready)
        #expect(report.diagnostics.submitted == 2)
        #expect(report.diagnostics.lastSubmitted == 6)

        // After yielding there is no endpoint to report.
        await device.deactivate()
        try await device.requestInputDiagnostics()
        // wait-exempt: a quiet period: requesting diagnostics after deactivate emits no further report for 50 ms.
        for _ in 0..<50 where diagnostics.values.count == 1 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(diagnostics.values.count == 1)
    }

    @Test(.bug(id: "simulated-device-cannot-drive-tutorial-inputs",
               "The simulated device has no input diagnostics, and the onboarding's 'open session' step relies on them to read joystick right, so without hardware this step cannot pass"))
    func windowJoystickOpensThePracticeConversationThroughTheTutorial() async throws {
        let device = SimulatedDevice(renderer: MirrorRendererStub())
        let coordinator = DisplayCoordinator(
            voiceCoordinator: makeTestVoiceCoordinator(
                usageStats: TestUsageStatsStore(), sleepClock: ImmediateSleepClock()),
            displayBuilder: DefaultDisplaySnapshotBuilder(),
            transport: device,
            projectionPublisher: device,
            endpointStore: DeviceEndpointStore(),
            sleepClock: ImmediateSleepClock(),
            snapshotRebuildMinimumInterval: 0)
        await device.activate(bindingGeneration: EndpointBindingGeneration(rawValue: 1))
        coordinator.start()
        defer { await coordinator.stop() }
        try #require(await eventuallyHolds { await MainActor.run { coordinator.connectionState.phase == .ready } })

        // Onboarding stays on the detail page of the practice task, waiting for the user to open a session on the screen.
        let tutorial = DeviceTutorialCoordinator()
        tutorial.boardChanged = { [weak coordinator] in coordinator?.setTutorialBoard($0) }
        tutorial.boardIsAcknowledged = { [weak coordinator] in coordinator?.tutorialBoardAcknowledged == true }
        tutorial.practiceTargetIsFocused = { true }
        let focusRequests = FocusCounter()
        tutorial.focusPractice = { focusRequests.value += 1 }
        coordinator.tutorial = tutorial
        tutorial.start()
        var saved = tutorial.snapshot
        saved.step = .openConversation
        tutorial.restore(saved)
        tutorial.setReady(true)
        tutorial.navigation(DisplayNavigationState(
            page: .detail,
            detailTaskID: TaskCardInteractionIdentifiers.taskID(for: "onboarding-A"),
            viewedSnapshotNumber: 1))
        try #require(await eventuallyHolds { await MainActor.run { coordinator.tutorialBoardAcknowledged } })

        let binding = OnboardingInputDiagnosticsBinding()
        binding.start(inputDiagnostics: device.inputDiagnostics, display: coordinator)
        defer { binding.stop() }
        // Each round onboarding first requests a report to establish a baseline, and only later input counts.
        try await device.requestInputDiagnostics()
        // wait-exempt: a quiet period: the baseline diagnostics report triggers no focus request for 50 ms.
        for _ in 0..<50 where focusRequests.value == 0 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(focusRequests.value == 0)

        device.sendJoystick(.right)
        try await device.requestInputDiagnostics()
        await eventuallyHolds { await MainActor.run { focusRequests.value == 1 } }
    }

    /// Key 4 takes the same inbound path as the real device: on a real device the device runtime computes `sourceSwitchRequested` from the input state report
    /// (wire.md "Address 1 input and Session"), and the host consumes it itself to switch the display source.
    @Test(.bug(id: "simulated-device-key4-bypasses-device-input",
               "The simulator's switch-display-source button calls the on-screen service directly and is not treated as the device's key 4 going through the input path"))
    func sourceSwitchKeyReportsTheSameInboundEventAsTheDevice() async throws {
        let device = SimulatedDevice(renderer: MirrorRendererStub())
        let generation = EndpointBindingGeneration(rawValue: 3)
        let inbound = StreamCollector(device.inboundEvents)
        await device.activate(bindingGeneration: generation)

        device.sendSourceSwitch()

        try #require(await eventuallyHolds { inbound.values.count == 1 })
        let observation = try #require(inbound.values.first)
        #expect(observation.bindingGeneration == generation)
        guard case .sourceSwitchRequested = observation.event else {
            Issue.record("Expected a source switch request, got \(observation.event)")
            return
        }

        // After yielding the window is read-only: key presses no longer go upstream.
        await device.deactivate()
        device.sendSourceSwitch()
        // wait-exempt: a quiet period: key presses after deactivate emit no further inbound event for 50 ms.
        for _ in 0..<50 where inbound.values.count == 1 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(inbound.values.count == 1)
    }

    @Test(.bug(id: "simulated-device-keys-never-reach-plugin-holder",
               "When the simulated device takes over, the window's keys and joystick do not reach the plugin in the slot: the on-screen service takes plugin input only from the real-device runtime"))
    func keysAndJoystickGoToThePluginWhileTheDisplayFaceIsStreaming() async throws {
        let device = SimulatedDevice(renderer: MirrorRendererStub())
        let generation = EndpointBindingGeneration(rawValue: 1)
        let inbound = StreamCollector(device.inboundEvents)
        let pluginInput = StreamCollector(device.pluginInputEvents)
        await device.activate(bindingGeneration: generation)

        // Dashboard on screen: keys and joystick go into host inbound events and produce no plugin input.
        device.sendKey(.key2Down)
        device.sendJoystick(.right)
        try #require(await eventuallyHolds { inbound.values.count == 2 })
        #expect(pluginInput.values.isEmpty)

        // Entering streaming: first send a reset to the plugin, and the host's input state is invalidated accordingly.
        device.displayModeChanged(enteringStreaming: true)
        try #require(await eventuallyHolds { inbound.values.count == 3 })
        guard case .inputStateInvalidated = inbound.values.last?.event else {
            Issue.record("Expected the host input state to be invalidated, got \(String(describing: inbound.values.last?.event))")
            return
        }
        try #require(await eventuallyHolds { pluginInput.values.count >= 1 })
        let reset = try #require(pluginInput.values.first)
        #expect(reset.kind == .reset && reset.inputGeneration == 1)

        // During streaming: keys and joystick go to the plugin, with increasing event numbers and this generation of input, and no longer go into host inbound events.
        device.sendKey(.key2Down)
        device.sendJoystick(.up)
        try #require(await eventuallyHolds { pluginInput.values.count >= 3 })
        #expect(pluginInput.values.dropFirst().map(\.kind) == [.key, .joystickDirection])
        #expect(pluginInput.values.dropFirst().map(\.eventID) == [2, 3])
        #expect(pluginInput.values.dropFirst().allSatisfy { $0.inputGeneration == 1 })
        // wait-exempt: a quiet period: keys and joystick during streaming emit no host inbound event for 50 ms.
        for _ in 0..<50 where inbound.values.count == 3 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(inbound.values.count == 3)

        // Leaving streaming: the host's input state is invalidated again, and later input returns to the host.
        device.displayModeChanged(enteringStreaming: false)
        try #require(await eventuallyHolds { inbound.values.count == 4 })
        device.sendJoystick(.center)
        await eventuallyHolds { inbound.values.count == 5 }
        #expect(pluginInput.values.count == 3)
    }

    @Test(.bug(id: "simulated-window-drove-firmware-outside-the-device",
               "The window's key handling calls the firmware screen directly: while a plugin is on screen it still drives an invisible built-in picture, and keys do not reach the plugin"))
    func boardPageReceivesPhysicalInputOnlyWhileItIsOnScreen() async throws {
        let renderer = MirrorRendererStub()
        let device = SimulatedDevice(renderer: renderer)
        await device.activate(bindingGeneration: EndpointBindingGeneration(rawValue: 1))
        device.takeRenderer()

        // Dashboard on screen: the device's key edges and joystick directions are handed to the dashboard page unchanged.
        device.sendKey(.key2Down)
        device.sendJoystick(.right)
        device.sendJoystick(.down)
        #expect(renderer.keys == [.key2Down])
        #expect(renderer.joysticks == [.right, .down])

        // Plugin on screen (during streaming): the same key press no longer reaches the dashboard page.
        device.displayModeChanged(enteringStreaming: true)
        device.sendKey(.key3Down)
        device.sendJoystick(.left)
        #expect(renderer.keys == [.key2Down])
        #expect(renderer.joysticks == [.right, .down])

        // Leaving streaming: a held joystick re-centers; afterwards the dashboard page receives input again.
        device.displayModeChanged(enteringStreaming: false)
        #expect(renderer.joysticks == [.right, .down, .center])
        device.sendJoystick(.up)
        #expect(renderer.joysticks == [.right, .down, .center, .up])

        // Window loses focus: a held joystick returns to released, and the dashboard page likewise receives the re-center.
        device.endSustainedInput()
        #expect(renderer.joysticks == [.right, .down, .center, .up, .center])
    }

    @Test(.bug(id: "simulated-device-held-input-never-released",
               "After the simulated device window loses focus or collapses it receives no release, and the plugin keeps receiving the held direction"))
    func heldInputSpringsBackWhenItsReleaseCannotArrive() async throws {
        let device = SimulatedDevice(renderer: MirrorRendererStub())
        let pluginInput = StreamCollector(device.pluginInputEvents)
        await device.activate(bindingGeneration: EndpointBindingGeneration(rawValue: 1))
        device.displayModeChanged(enteringStreaming: true)
        try #require(await eventuallyHolds { pluginInput.values.count == 1 })

        // Held during streaming: the down edge and direction go to the plugin.
        device.sendKey(.key2Down)
        device.sendJoystick(.right)
        try #require(await eventuallyHolds { pluginInput.values.count == 3 })

        // A release is not received (window loses focus, collapses): the device's keys and joystick return to released, and the plugin likewise receives the up edge and re-center.
        device.endSustainedInput()
        try #require(await eventuallyHolds { pluginInput.values.count >= 5 })
        #expect(pluginInput.values.dropFirst(3).map(\.kind) == [.key, .joystickDirection])
        #expect(pluginInput.values.dropFirst(3).map(\.value) == [0, 0])

        // An input that has already been released is not released again.
        device.endSustainedInput()
        // wait-exempt: a quiet period: calling endSustainedInput when nothing is held emits no plugin input for 50 ms.
        for _ in 0..<50 where pluginInput.values.count == 5 {
            try await Task.sleep(for: .milliseconds(1))
        }
        #expect(pluginInput.values.count == 5)

        // An input still held at yield is released on the old binding: the window is read-only afterwards and will not wait for the user's release.
        device.sendJoystick(.down)
        try #require(await eventuallyHolds { pluginInput.values.count == 6 })
        await device.deactivate()
        await eventuallyHolds { pluginInput.values.count == 7 }
        #expect(pluginInput.values.last?.kind == .joystickDirection)
        #expect(pluginInput.values.last?.value == DevicePluginDisplayInputEvent.Direction.center.rawValue)
    }

    @Test(.bug(id: "simulated-device-hidden-window-still-feeds-shared-renderer",
               "After the simulated device window collapses it still feeds snapshots to the shared rendering library, displacing the sample dashboard of the settings-page sort preview"))
    func monitorSnapshotsReachTheRendererOnlyWhileTheWindowOwnsIt() {
        let renderer = MirrorRendererStub()
        let device = SimulatedDevice(renderer: renderer)
        let snapshots = PassthroughSubject<DisplaySnapshot?, Never>()
        device.bind(snapshots: snapshots.eraseToAnyPublisher())

        snapshots.send(snapshot(sequence: 1, board: board(ordering: .default)))
        #expect(renderer.submittedFrameSequences.isEmpty)

        // On taking over the rendering library, resend the most recent one, so the picture need not wait for the next dashboard change.
        device.takeRenderer()
        #expect(renderer.submittedFrameSequences == [1])
        snapshots.send(snapshot(sequence: 2, board: board(ordering: .needsYouFirst)))
        #expect(renderer.submittedFrameSequences == [1, 2])

        device.releaseRenderer()
        snapshots.send(snapshot(sequence: 3, board: board(ordering: .freshness)))
        #expect(renderer.submittedFrameSequences == [1, 2])
    }
}

// MARK: - Utilities

@MainActor
private final class FocusCounter {
    var value = 0
}

private func board(ordering: AgentSessionOrdering) -> TaskBoardSnapshot {
    DeviceSessionSamples.board(ordering: ordering)
}

private func snapshot(sequence: UInt64, board: TaskBoardSnapshot) -> DisplaySnapshot {
    DisplaySnapshot(
        sequence: sequence, mode: .multiTaskBoard, taskBoard: board,
        generatedAt: Date(timeIntervalSinceReferenceDate: 800_000_000))
}

private func envelope(
    sequence: UInt64, board: TaskBoardSnapshot, generation: EndpointBindingGeneration
) -> DisplayProjectionEnvelope {
    DisplayProjectionEnvelope(
        target: LogicalEndpointID(rawValue: "primary-screen"),
        bindingGeneration: generation,
        snapshot: snapshot(sequence: sequence, board: board))
}

private func openHostSession(taskID: UInt64, snapshotSequence: UInt64) -> ScreenSemanticInteractionAction {
    ScreenSemanticInteractionAction(kind: .openHostSession, taskID: taskID, snapshotSequence: snapshotSequence)
}

private func semanticInteractions(_ observations: [ScreenInboundObservation]) -> [ScreenSemanticInteractionAction] {
    observations.compactMap {
        if case .semanticInteraction(let action) = $0.event { return action }
        return nil
    }
}

/// Accumulates the arrivals of a stream for polling assertions.
private final class StreamCollector<Element: Sendable>: @unchecked Sendable {
    private final class Buffer: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Element] = []
        func append(_ element: Element) { lock.withLock { stored.append(element) } }
        var values: [Element] { lock.withLock { stored } }
    }

    private let buffer: Buffer
    private let task: Task<Void, Never>

    init(_ stream: AsyncStream<Element>) {
        let buffer = Buffer()
        self.buffer = buffer
        task = Task {
            for await element in stream {
                buffer.append(element)
            }
        }
    }

    deinit { task.cancel() }

    var values: [Element] { buffer.values }
}

/// Stand-in for the firmware screen: records the transaction numbers fed in and the key edges and joystick directions the dashboard page received; `intent` is the firmware intent taken next.
@MainActor
private final class MirrorRendererStub: DeviceMirrorRenderer {
    private(set) var submittedFrameSequences: [UInt64] = []
    private(set) var lastSubmittedPayload: Data?
    var intent: ScreenSemanticInteractionAction?
    private(set) var keys: [ScreenPhysicalInputKind] = []
    private(set) var joysticks: [ScreenJoystickDirection] = []

    func beginDeviceMirrorSession() {}
    func resetDeviceMirrorSession() {}
    func submit(downlink payload: Data, frameSequence: UInt64) -> Bool {
        submittedFrameSequences.append(frameSequence)
        lastSubmittedPayload = payload
        return true
    }

    func takeIntent() -> ScreenSemanticInteractionAction? {
        defer { intent = nil }
        return intent
    }

    func isShowingDetail() -> Bool { false }
    func focusedTaskID() -> UInt64 { 0 }
    func key(_ kind: ScreenPhysicalInputKind) { keys.append(kind) }
    func joystick(_ direction: ScreenJoystickDirection) { joysticks.append(direction) }
}
