import Darwin
import Foundation
import SlashVibeDomain
@testable import SlashVibeInfrastructure
import SlashVibeDeviceProtocols
import Testing
import SlashVibeDeviceRuntimeCore
@testable import SlashVibeDeviceClient

/// IPC contract tests for six ports × normal / disconnect / helper crash: a real Unix domain socket runs between the real server (fake port wiring)
/// and the real client. For disconnect/timeout semantics see
/// device-runtime-ipc-v1, "Error model".
@Suite
struct DeviceRuntimeIPCContractTests {
    private func waitFor<T: Sendable>(
        timeout: TimeInterval = 5,
        _ probe: @Sendable () async -> T?
    ) async -> T? {
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            if let value = await probe() { return value }
            try? await Task.sleep(for: .milliseconds(20))
        }
        return nil
    }

    private enum StreamProbe<T: Sendable>: Sendable {
        case element(T)
        case ended
        case timedOut
    }

    private func firstElement<T: Sendable>(of stream: AsyncStream<T>) async -> T? {
        let probe = await probeStream(stream, timeout: 5)
        if case .element(let value) = probe { return value }
        return nil
    }

    /// ended = the stream terminated within the time limit (disconnect semantics); timedOut = no event within the time limit and not terminated.
    private func probeStream<T: Sendable>(
        _ stream: AsyncStream<T>, timeout: TimeInterval
    ) async -> StreamProbe<T> {
        await withTaskGroup(of: StreamProbe<T>.self) { group in
            group.addTask {
                var iterator = stream.makeAsyncIterator()
                return await iterator.next().map { .element($0) } ?? .ended
            }
            group.addTask {
                try? await Task.sleep(for: .seconds(timeout))
                return .timedOut
            }
            let value = await group.next() ?? .timedOut
            group.cancelAll()
            return value
        }
    }

    // MARK: - Normal

    @Test
    func handshakeDeliversCapabilities() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        let capabilities = try await client.connect(socketPath: harness.socketPath)
        #expect(capabilities == DeviceRuntimeIPCCapabilities(
            supportsFragmentation: true,
            supportsBidirectionalEvents: true,
            hasCurrentProjectionBinding: false))
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func runtimePortOpsAndStreamsRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        let states = client.runtime.connectionStates
        let inbound = client.runtime.inboundEvents
        await client.runtime.start()
        try await client.runtime.sendInputCommand(.pressPrimary)
        let taken = USBUserActionResult(kind: .openHostSession, operationNumber: 7, taskID: 42, outcome: .succeeded)
        let generation = EndpointBindingGeneration(rawValue: 3)
        try await client.runtime.sendUserActionResult(taken, expectedGeneration: generation)
        let recording = USBRecordingState(phase: .started, round: 42)
        try await client.runtime.sendRecordingState(recording, expectedGeneration: generation)
        await client.runtime.stop()

        // The open result and the action it belongs to arrive through the same inbound stream and the same connection generation.
        harness.runtime.emit(.init(phase: .ready, bindingGeneration: generation))
        let open = ScreenInboundEvent.semanticInteraction(ScreenSemanticInteractionAction(
            kind: .openHostSession, taskID: 42, snapshotSequence: 2, operationNumber: 7))
        harness.runtime.emit(.init(event: open, bindingGeneration: generation))

        let state = await firstElement(of: states)
        let observation = await firstElement(of: inbound)
        #expect(state?.phase == .ready)
        #expect(observation?.event == open)
        #expect(harness.runtime.startCount == 1)
        #expect(harness.runtime.stopCount == 1)
        #expect(harness.runtime.inputCommands == [.pressPrimary])
        #expect(harness.runtime.userActionResults.map(\.0) == [taken])
        #expect(harness.runtime.userActionResults.map(\.1) == [generation])
        #expect(harness.recordingStates.states.map(\.0) == [recording])
        #expect(harness.recordingStates.states.map(\.1) == [generation])

        // Host display state likewise reaches the helper by connection generation.
        try await client.sendHostDisplayState(.asleep, expectedGeneration: .init(rawValue: 11))
        let recordedDisplay = await waitFor {
            harness.hostDisplayStates.states.isEmpty ? nil : harness.hostDisplayStates.states
        }
        #expect(recordedDisplay == [.asleep])
        #expect(harness.hostDisplayStates.generations == [.init(rawValue: 11)])
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func projectionOpsRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        harness.projection.bind(context: CDCProjectionContext(
            binding: CDCSessionBinding(
                source: ObjectIdentifier(harness.projection), sessionID: 42, generation: 6),
            deviceInfo: .ipcFixture))
        // In the real transport a binding change is always accompanied by a connection state change; the capability snapshot is recomputed and delivered along with the connection state.
        harness.runtime.emit(.init(phase: .ready, bindingGeneration: .init(rawValue: 6)))
        let bound = await waitFor { client.projection.hasCurrentProjectionBinding ? true : nil }
        #expect(bound != nil)

        let context = client.projection.currentProjectionContext(expectedGeneration: .init(rawValue: 6))
        #expect(context?.binding.sessionID == 42)
        #expect(context?.binding.generation == 6)
        #expect(context?.deviceInfo == .ipcFixture)

        let frame = ScreenPacketFrame(kind: .displaySnapshotFrame, sequence: 9, payload: Data([1, 2, 3]))
        let receipt = await client.projection.publishProjection([frame], context: context!)
        #expect(receipt == .submitted)
        #expect(harness.projection.publishedFrames.count == 1)
        #expect(harness.projection.publishedFrames.first?.first?.payload == Data([1, 2, 3]))

        let stale = client.projection.currentProjectionContext(expectedGeneration: .init(rawValue: 999))
        #expect(stale == nil)
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func pluginDisplayOpsRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        try await client.pluginDisplay.startSession()
        #expect(harness.pluginDisplay.startCount == 1)

        try await client.pluginDisplay.submitFrame(jpeg: Data([0xFF, 0xD8, 0x01]))
        try await client.pluginDisplay.stopSession()
        #expect(harness.pluginDisplay.submittedFrames == [Data([0xFF, 0xD8, 0x01])])
        #expect(harness.pluginDisplay.stopCount == 1)

        harness.pluginDisplay.startError = PluginDisplaySessionError.sessionInactive
        await #expect(throws: Error.self) {
            try await client.pluginDisplay.startSession()
        }
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func settingsOpsAndResponseStreamRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        let responses = client.settings.settingsResponses
        let command = ScreenSettingsCommand(
            kind: .applyPatch, requestID: 5, expectedRevision: 2,
            fieldMask: [.brightness],
            values: .init(
                joystickOrientation: .normal, brightnessPercent: 80,
                soundEffectsEnabled: true, startupSoundEnabled: false, startupPreset: .mac))
        try await client.settings.sendSettingsCommand(command)
        let pcm = Data(repeating: 0x11, count: 200_000)
        try await client.settings.uploadSoundAsset(slot: .startup, pcm: pcm, requestID: 9)
        try await client.settings.clearSoundAsset(slot: .attention, requestID: 10)

        harness.settings.emit(ScreenSettingsResponse(
            kind: .patchResult, status: .ok, requestID: 5,
            authoritativeSnapshot: .init(revision: 3, values: .wireDefaults),
            fieldMask: [.brightness], detail: 0))
        let response = await firstElement(of: responses)

        #expect(harness.settings.commands == [command])
        #expect(harness.settings.uploads.map(\.0) == [.startup])
        #expect(harness.settings.uploads.first?.1 == pcm)
        #expect(harness.settings.clears.count == 1 && harness.settings.clears[0].0 == .attention && harness.settings.clears[0].1 == 10)
        #expect(response?.status == .ok)
        #expect(response?.requestID == 5)
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func debugOpsRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        let health = try await client.debug.queryRunningFirmwareHealth()
        let version = try await client.debug.queryRunningFirmwareVersion()
        let battery = try await client.debug.readTXBattery()
        try await client.debug.sendInputCommand(.switchBoardNext)
        let inspection = try await client.debug.inspectScreenDebug()

        #expect(health == harness.debug.health)
        #expect(version == "0.3.24")
        #expect(battery == harness.debug.battery)
        #expect(harness.debug.inputCommands == [.switchBoardNext])
        #expect(inspection.device == harness.debug.inspection.device)
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func maintenanceAndOTASessionRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        let session = try await client.maintenance.acquireFirmwareUpdateSession()
        let events = session.events
        harness.maintenance.session.emit(.connected(path: "/dev/cu.fake"))
        let result = USBMaintenanceResult(
            operation: .screenBegin, sequence: 3,
            detail: .acknowledgement(argument: 100_000, acceptedLength: 32))
        harness.maintenance.session.emit(.result(result))
        let request = try USBMaintenanceRequest(
            operation: .screenBegin, sequence: 3, argument: 100_000, payload: Data(repeating: 0xAB, count: 32))
        try await session.send(request)
        try await session.send(debugCommand: "SVDBG:TXUSB STATUS")
        await session.release()

        // A maintenance request and a debug command are each one op; the result is forwarded as is through the event stream, like text lines.
        #expect(await firstElement(of: events) == .connected(path: "/dev/cu.fake"))
        #expect(await firstElement(of: events) == .result(result))
        #expect(await waitFor { harness.maintenance.session.requests } == [request])
        #expect(await waitFor { harness.maintenance.session.debugCommands } == ["SVDBG:TXUSB STATUS"])
        #expect(harness.maintenance.session.releaseCount == 1)

        _ = try await client.maintenance.inspectCurrentDevice()
        #expect(harness.maintenance.inspectionCount == 1)
        try await client.maintenance.restartCurrentDevice()
        #expect(harness.maintenance.restartCount == 1)
        await client.shutdown()
        await harness.server.stop()
    }

    @Test
    func domainErrorsMapBackToTypedErrors() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)
        harness.maintenance.restartError = ScreenFirmwareDeviceRestartError.deviceNotReady

        await #expect(throws: ScreenFirmwareDeviceRestartError.deviceNotReady) {
            try await client.maintenance.restartCurrentDevice()
        }
        await client.shutdown()
        await harness.server.stop()
    }

    // MARK: - Disconnect / timeout / helper crash

    /// Disconnect semantics (error model): in-flight requests fail, the connection state re-sends disconnected, streams stay alive to reconnect;
    /// explicit shutdown terminates the streams. A helper crash and a server stop follow the same semantics.
    @Test
    func connectionLossFailsInFlightAndSynthesizesDisconnected() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)
        harness.settings.hangCommands = true

        let states = client.runtime.connectionStates
        let inFlight = Task {
            try await client.settings.sendSettingsCommand(
                ScreenSettingsCommand(kind: .getSnapshot, requestID: 1, values: .wireDefaults))
        }
        try? await Task.sleep(for: .milliseconds(200))
        await harness.server.stop()

        var thrown: (any Error)?
        do {
            _ = try await inFlight.value
        } catch {
            thrown = error
        }
        guard let thrown, case DeviceRuntimeIPCConnectionError.connClosed = thrown else {
            Issue.record("expected connClosed, got \(String(describing: thrown))")
            return
        }
        let probe = await probeStream(states, timeout: 2)
        guard case .element(let state) = probe, state.phase == .disconnected else {
            Issue.record("expected synthesized disconnected element, got \(probe)")
            return
        }
        await client.shutdown()
        let afterShutdown = await probeStream(client.runtime.connectionStates, timeout: 1)
        guard case .ended = afterShutdown else {
            Issue.record("explicit shutdown must finish streams, got \(afterShutdown)")
            return
        }

        // Helper crash = device disconnect: likewise re-sends disconnected, streams are not terminated (the supervisor restarts and reconnects).
        let directory = URL(fileURLWithPath: "/tmp", isDirectory: true)
            .appendingPathComponent("dr-ipc-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(
            at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: directory) }
        let socketPath = directory.appendingPathComponent("runtime.sock").path

        let toolURL = Bundle(for: FakeRuntimePort.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("slashvibe-device-runtime")
        guard FileManager.default.isExecutableFile(atPath: toolURL.path) else {
            Issue.record("helper binary missing at \(toolURL.path)")
            return
        }
        // The helper is launched with posix_spawn and reaped by this test itself. Process.waitUntilExit() is not used:
        // in Swift concurrency, a suspension between launch and wait may land on a different thread, and it may never receive the exit notification.
        let helperPID = try spawnHelper(at: toolURL, socketPath: socketPath)

        let socketReady = await waitFor(timeout: 10) {
            FileManager.default.fileExists(atPath: socketPath) ? true : nil
        }
        #expect(socketReady != nil)

        let crashClient = DeviceRuntimeIPCClient()
        try await crashClient.connect(socketPath: socketPath)
        kill(helperPID, SIGKILL)
        var helperStatus: Int32 = 0
        #expect(waitpid(helperPID, &helperStatus, 0) == helperPID)

        let crashStates = crashClient.runtime.connectionStates
        var crashThrown: (any Error)?
        do {
            try await crashClient.debug.sendInputCommand(.pressPrimary)
        } catch {
            crashThrown = error
        }
        guard let crashThrown, case DeviceRuntimeIPCConnectionError.connClosed = crashThrown else {
            Issue.record("expected connClosed after helper crash, got \(String(describing: crashThrown))")
            return
        }
        let crashProbe = await probeStream(crashStates, timeout: 2)
        guard case .element(let crashState) = crashProbe, crashState.phase == .disconnected else {
            Issue.record("expected synthesized disconnected element, got \(crashProbe)")
            return
        }
        await crashClient.shutdown()
    }

    @Test
    func requestTimeoutFailsAndDropsLateResponse() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient(
            budgets: DeviceRuntimeIPCRequestBudgets(
                general: 0.5, uploadSoundAsset: 0.5, acquireSession: 0.5,
                otaSendRequest: 0.5, inspectScreenDebug: 0.5))
        try await client.connect(socketPath: harness.socketPath)
        harness.settings.hangCommands = true

        var thrown: (any Error)?
        do {
            try await client.settings.sendSettingsCommand(
                ScreenSettingsCommand(kind: .getSnapshot, requestID: 2, values: .wireDefaults))
        } catch {
            thrown = error
        }
        guard let thrown, case DeviceRuntimeIPCConnectionError.timeout = thrown else {
            Issue.record("expected timeout, got \(String(describing: thrown))")
            return
        }
        // The connection is still usable: a late orphan response is discarded and does not affect later requests.
        harness.settings.hangCommands = false
        try await client.debug.sendInputCommand(.pressPrimary)
        await client.shutdown()
        await harness.server.stop()
    }

    // MARK: - Direct surface of the port family (LED / tutorial polling / input diagnostics)

    /// Requests and event streams on the direct surface (LED / input diagnostics / display channel) all round-trip over a real socket.
    @Test
    func directSurfacesRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        let observation = try await client.boardLED.requestLED(enabled: true)
        try await client.requestInputDiagnostics()

        #expect(observation == harness.directSurfaces.ledObservation)
        #expect(harness.directSurfaces.ledRequests == [true])
        #expect(harness.directSurfaces.inputDiagnosticsRequests == 1)

        let diagnostics = ScreenDebugInputDiagnosticsObservation(
            diagnostics: ScreenDebugInputDiagnostics(
                ready: true, depth: 4, submitted: 10, consumed: 9,
                rejectedNotReady: 0, rejectedFull: 0, discardedStale: 1, resets: 0,
                lastSubmitted: 8, lastConsumed: 7),
            bindingGeneration: EndpointBindingGeneration(rawValue: 3))
        let inputDiagnostics = client.inputDiagnostics
        harness.directSurfaces.emitInputDiagnostics(diagnostics)
        let receivedDiagnostics = await firstElement(of: inputDiagnostics)
        #expect(receivedDiagnostics == diagnostics)

        let channels = client.displayChannelStates
        harness.directSurfaces.emitDisplayChannel(.plugin)
        let received = await firstElement(of: channels)
        #expect(received == .plugin)

        await client.shutdown()
        await harness.server.stop()
    }

    /// Explicit client shutdown finishes every exposed event stream, including plugin input and display channel state.
    @Test
    func shutdownFinishesPluginInputAndDisplayChannelStreams() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        let pluginInputs = client.pluginInputEvents
        let displayChannels = client.displayChannelStates
        await client.shutdown()

        let pluginResult = await probeStream(pluginInputs, timeout: 2)
        guard case .ended = pluginResult else {
            Issue.record("expected pluginInputEvents to end on shutdown, got \(pluginResult)")
            return
        }
        let channelResult = await probeStream(displayChannels, timeout: 2)
        guard case .ended = channelResult else {
            Issue.record("expected displayChannelStates to end on shutdown, got \(channelResult)")
            return
        }
        await harness.server.stop()
    }

    // MARK: - Reverse requests (CLI control surface forwarding)

    @Test
    func reverseCLIRequestRoundTrip() async throws {
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: harness.socketPath)

        await client.setScreenOTAHandler { request in
            ScreenFirmwareUpdateControlResponse(id: request.id, ok: true, snapshot: nil)
        }
        await client.setScreenDebugHandler { request in
            ScreenDebugControlResponse(id: request.id, ok: true)
        }

        let otaRequest = ScreenFirmwareUpdateControlRequest(
            id: UUID(), command: .status)
        let otaResult = try await harness.server.sendRequestToHost(
            .cliScreenOta, args: JSONEncoder().encode(otaRequest), timeout: 5)
        let otaResponse = try JSONDecoder().decode(
            ScreenFirmwareUpdateControlResponse.self, from: otaResult ?? Data())
        #expect(otaResponse.ok == true)
        #expect(otaResponse.id == otaRequest.id)

        let debugRequest = ScreenDebugControlRequest(id: UUID(), command: .health)
        let debugResult = try await harness.server.sendRequestToHost(
            .cliScreenDebug, args: JSONEncoder().encode(debugRequest), timeout: 5)
        let debugResponse = try JSONDecoder().decode(
            ScreenDebugControlResponse.self, from: debugResult ?? Data())
        #expect(debugResponse.ok == true)
        #expect(debugResponse.id == debugRequest.id)
        await client.shutdown()
        await harness.server.stop()
    }

    // MARK: - Reconnect (helper restart semantics)

    @Test
    func reconnectReplaysRuntimeStartAndKeepsStreamsAlive() async throws {
        let first = DeviceRuntimeIPCContractHarness()
        defer { first.cleanup() }
        try await first.start()
        let client = DeviceRuntimeIPCClient()
        try await client.connect(socketPath: first.socketPath)
        let states = client.runtime.connectionStates
        await client.runtime.start()
        #expect(first.runtime.startCount == 1)

        let second = DeviceRuntimeIPCContractHarness()
        defer { second.cleanup() }
        try await second.start()
        await first.server.stop()

        // Reconnect points to the new socket path of the new helper; the read loop may not yet have observed EOF on the old connection,
        // so an attach race only needs a retry on connClosed failure.
        var reconnected = false
        let deadline = Date().addingTimeInterval(5)
        while Date() < deadline {
            do {
                _ = try await client.reconnect(socketPath: second.socketPath)
                reconnected = true
                break
            } catch {
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        #expect(reconnected)

        // runtime.start is replayed from the host-side record (stateless helper restart).
        let replayed = await waitFor { second.runtime.startCount == 1 ? true : nil }
        #expect(replayed != nil)

        // A stream subscribed before the disconnect survives the restart: it first receives a synthesized disconnected, then the new session state.
        second.runtime.emit(.init(phase: .ready, bindingGeneration: .init(rawValue: 8)))
        var readyState: ScreenConnectionState?
        let readyDeadline = Date().addingTimeInterval(3)
        while Date() < readyDeadline, readyState == nil {
            if case .element(let state) = await probeStream(states, timeout: 1),
               state.phase == .ready {
                readyState = state
            }
        }
        #expect(readyState != nil)
        await client.shutdown()
        await second.server.stop()
    }

    @Test
    func connectReplaysRuntimeStartIssuedBeforeSession() async throws {
        // Startup race regression: the host's runtime.start may precede session establishment (the supervisor launching
        // the helper runs concurrently with coordinator startup); on the no-session path the request failure is swallowed and only the memo remains;
        // after the session is established, connect replays it uniformly and converges.
        let harness = DeviceRuntimeIPCContractHarness()
        defer { harness.cleanup() }
        try await harness.start()

        let client = DeviceRuntimeIPCClient()
        await client.runtime.start()
        #expect(harness.runtime.startCount == 0)

        try await client.connect(socketPath: harness.socketPath)
        let replayed = await waitFor { harness.runtime.startCount == 1 ? true : nil }
        #expect(replayed != nil)
        await client.shutdown()
        await harness.server.stop()
    }

    // MARK: - Helper supervision (real helper binary)

    @Test
    func supervisorRestartsHelperAfterCrash() async throws {
        let toolURL = Bundle(for: FakeRuntimePort.self).bundleURL.deletingLastPathComponent()
            .appendingPathComponent("slashvibe-device-runtime")
        guard FileManager.default.isExecutableFile(atPath: toolURL.path) else {
            Issue.record("helper binary missing at \(toolURL.path)")
            return
        }

        let hostLogs = LogCapture()
        let client = DeviceRuntimeIPCClient(log: hostLogs.handler)
        let supervisor = DeviceRuntimeHelperSupervisor(
            client: client,
            configuration: .init(
                helperExecutableURL: toolURL,
                restartBackoffSeconds: [0.2],
                attachTimeoutSeconds: 10),
            log: hostLogs.handler)
        await supervisor.start()

        // The capability snapshot is filled in via the hello handshake: supportsFragmentation being true means the connection is established.
        let firstReady = await waitFor(timeout: 10) {
            client.runtime.supportsFragmentation ? true : nil
        }
        #expect(firstReady != nil)

        let pid = await waitFor(timeout: 10) {
            await supervisor.currentHelperProcessIdentifier()
        }
        guard let pid else {
            Issue.record("supervisor did not report a helper pid")
            await supervisor.stop()
            return
        }
        kill(pid, SIGKILL)

        var secondReady: Bool?
        let deadline = Date().addingTimeInterval(15)
        while Date() < deadline {
            if client.runtime.supportsFragmentation {
                // The restart only counts as complete after the disconnect clears the capability snapshot and the handshake is redone; poll gaps avoid the race.
                secondReady = true
                break
            }
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(secondReady != nil)
        // Forensic chain of one crash restart: the host connection records the peer disconnect, the supervisor records the signal exit and backoff,
        // and after the new helper's handshake succeeds the supervisor records start success.
        let restartedLogged = await waitFor(timeout: 10) {
            hostLogs.messages().contains {
                $0.contains("deviceRuntime.helper started pid=") && $0.contains("attempt=#2")
            } ? true : nil
        }
        #expect(restartedLogged != nil)
        let hostLogSnapshot = hostLogs.all()
        #expect(hostLogSnapshot.contains {
            $0.message.contains("ipc.session end side=host session=#1 cause=peerClosed")
                && $0.level == .notice
        })
        #expect(hostLogSnapshot.contains {
            $0.message.contains("deviceRuntime.helper exited unexpectedly pid=\(pid)")
                && $0.message.contains("exit=signal(9)")
                && $0.message.contains("attempt=#1")
                && $0.level == .error
        })
        #expect(hostLogSnapshot.contains {
            $0.message == "ipc.session start side=host session=#2" && $0.level == .notice
        })
        await supervisor.stop()
        await client.shutdown()
        // An explicit shutdown closes the session first: the helper exiting by itself must no longer be recorded as an unexpected exit. Leave time for the exit callback.
        try? await Task.sleep(for: .milliseconds(300))
        #expect(hostLogs.messages().filter { $0.contains("exited unexpectedly") }.count == 1)
    }

}

/// Launches the helper subprocess and returns its pid; the exit status is reaped by the caller with `waitpid`.
private func spawnHelper(at toolURL: URL, socketPath: String) throws -> pid_t {
    var pid: pid_t = 0
    let arguments: [String] = [toolURL.path, "--socket-path", socketPath]
    let cArguments: [UnsafeMutablePointer<CChar>?] = arguments.map { strdup($0) }
    defer { cArguments.forEach { free($0) } }
    let result = posix_spawn(&pid, toolURL.path, nil, nil, cArguments, environ)
    guard result == 0 else { throw POSIXError(POSIXErrorCode(rawValue: result) ?? .EIO) }
    return pid
}
