import CryptoKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeDeviceClient
@testable import SlashVibeDeviceRuntimeCore

/// Contract tests for the device subprocess CDC transport over pw_hdlc: handshake, binding generation, discovery, dispatch and outbound.
@Suite
struct CDCTransportTests {
    // MARK: - Handshake

    @Test
    func handshakeOpensTheControlSessionEnumeratesMethodsAndBindsTheDeviceSession() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .ready) }

        let control = connection.controlRequests()
        #expect(control.map(\.method) == ["sys.protocol.hello", "sys.protocol.list"])
        #expect(control.map(\.id) == [1, 2])
        let binds = connection.bodies(at: .deviceBusiness)
        #expect(binds.count == 1)
        let bind = try #require(binds.first)
        #expect(bind.first == USBDeviceSession.bindType)
        #expect(bind.count == 9)
        #expect(bind.dropFirst().contains { $0 != 0 })

        let ready = try #require(states.latest { $0.phase == .ready })
        let deviceInfo = try #require(ready.deviceInfo)
        #expect(deviceInfo.firmwareVersion == "0.3.186")
        #expect(deviceInfo.board == "real_v6_boe_3_97_no_small")
        #expect(deviceInfo.mode == .application)
        #expect(deviceInfo.taskCapacity == 16)
        #expect(deviceInfo.controlMethods.contains(.hello))
        #expect(deviceInfo.supportsConfigSyncV2 == false)
        #expect(deviceInfo.soundAssetsSupported == true)
        #expect(ready.bindingGeneration == EndpointBindingGeneration(rawValue: 1))
        // The version query is a single address 2 diag.firmware.read: the id is allocated by the same control session, hello is not
        // resent, and the query does not touch the address 1 session (no degraded; the last status is still the first ready).
        let written = connection.writtenFrames.count
        #expect(try await transport.queryRunningFirmwareVersion() == "0.3.186")
        let versionRequests = connection.controlRequests().filter { $0.method == "diag.firmware.read" }
        #expect(versionRequests.map(\.id) == [3])
        #expect(connection.controlRequests().filter { $0.method == "sys.protocol.hello" }.map(\.id) == [1])
        #expect(connection.writtenFrames.count == written + 1)
        #expect(states.contains(phase: .ready, generation: 1))
        #expect(!states.contains(phase: .degraded))
        #expect(states.values.last?.phase == .ready)
    }

    /// When the device stays silent, the version query times out within budget and the session holds; a late reply injected in the in-flight window
    /// with a mismatched request id must not complete the query, and the next query completes normally with its own new request id.
    @Test
    func aVersionQueryTimesOutBoundedAndStaleRepliesDoNotCompleteLaterQueries() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .ready) }
        #expect(try await transport.queryRunningFirmwareVersion() == "0.3.186")
        let baselineID = try #require(
            connection.controlRequests().filter { $0.method == "diag.firmware.read" }.first?.id)

        connection.stopAnsweringControlQueries()
        async let pending = transport.queryRunningFirmwareVersion()
        try await connection.waitUntil { frames in
            frames.filter {
                $0.address == .controlMessage && String(decoding: $0.body, as: UTF8.self).contains("diag.firmware.read")
            }.count == 2
        }
        // Mismatched request id (replies with the old id while the in-flight one is the next): the query is not completed and times out within budget.
        connection.send(.controlMessage, Self.controlOK(id: baselineID, version: "9.9.9"))
        do {
            _ = try await pending
            Issue.record("expected the mismatched in-flight query to time out")
        } catch let error as ScreenFirmwareDeviceInspectionError {
            #expect(error == .responseTimeout)
        }
        // The session holds: no degraded, and the last status is still the first ready.
        #expect(!states.contains(phase: .degraded))
        #expect(states.values.last?.phase == .ready)

        // The next query uses a new request id; answer it by hand (the double is still in the silent configuration) and it completes normally.
        async let next = transport.queryRunningFirmwareVersion()
        try await connection.waitUntil { frames in
            frames.filter {
                $0.address == .controlMessage && String(decoding: $0.body, as: UTF8.self).contains("diag.firmware.read")
            }.count == 3
        }
        let nextID = try #require(
            connection.controlRequests().filter { $0.method == "diag.firmware.read" }.last?.id)
        #expect(nextID == baselineID + 2)
        connection.send(.controlMessage, Self.controlOK(id: nextID, version: "0.3.186"))
        #expect(try await next == "0.3.186")
    }

    /// Recovery and the regular app use the same query method: it can be queried right after hello, and the request id follows hello.
    @Test
    func recoveryModeAnswersTheSameVersionQuery() async throws {
        let connection = CDCConnectionDouble()
        connection.setIdentity { $0.mode = "recovery" }
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .degraded) }
        try await Task.sleep(for: .milliseconds(50))

        #expect(try await transport.queryRunningFirmwareVersion() == "0.3.186")
        #expect(connection.controlRequests().filter { $0.method == "diag.firmware.read" }.map(\.id) == [2])
        #expect(connection.controlRequests().filter { $0.method == "sys.protocol.hello" }.map(\.id) == [1])
    }

    private static func controlOK(id: UInt32, version: String) -> Data {
        Data(
            #"{"id":\#(id),"target":"ESP32P4","method":"diag.firmware.read","ok":{"version":"\#(version)","idf":"v5.5.1","sha256":"\#(String(repeating: "ab", count: 32))"}}"#
                .utf8)
    }

    @Test
    func helloIsRetriedOnTheSameConnectionWithTheSameRequestUntilTheDeviceAnswers() async throws {
        let connection = CDCConnectionDouble()
        connection.withholdHelloReplies(2)
        let transport = makeTransport([connection], helloAttemptInterval: .milliseconds(20))
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .ready) }

        let hellos = connection.controlRequests().filter { $0.method == "sys.protocol.hello" }
        #expect(hellos.map(\.id) == [1, 1, 1])
        let helloBodies = connection.bodies(at: .controlMessage).filter {
            String(decoding: $0, as: UTF8.self).contains("sys.protocol.hello")
        }
        #expect(helloBodies.count == 3)
        #expect(Set(helloBodies).count == 1)
        #expect(connection.openCount == 1)
        #expect(connection.closeCount == 0)
    }

    @Test
    func aSilentDeviceTimesOutTheHandshakeAndTheNextConnectionStartsFromHelloAgain() async throws {
        let first = CDCConnectionDouble()
        first.stopAnsweringHello()
        let second = CDCConnectionDouble()
        let transport = makeTransport([first, second], helloAttemptInterval: .milliseconds(10))
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { second.openCount == 1 }
        #expect(first.controlRequests().filter { $0.method == "sys.protocol.hello" }.count == 10)
        #expect(first.closeCount == 1)
        let disconnect = try #require(states.latest { $0.phase == .disconnected })
        #expect(disconnect.reason?.hasPrefix("Screen handshake timed out") == true)

        try await screenLinkEventually { states.contains(phase: .ready, generation: 2) }
        #expect(second.controlRequests().map(\.id) == [1, 2])
    }

    @Test
    func recoveryModeSkipsMethodEnumerationAndSessionBinding() async throws {
        let connection = CDCConnectionDouble()
        connection.setIdentity { $0.mode = "recovery" }
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .degraded) }
        try await Task.sleep(for: .milliseconds(50))

        #expect(connection.controlRequests().map(\.method) == ["sys.protocol.hello"])
        #expect(connection.bodies(at: .deviceBusiness).isEmpty)
        let degraded = try #require(states.latest { $0.phase == .degraded })
        #expect(degraded.deviceInfo?.mode == .recovery)
        #expect(degraded.deviceInfo?.firmwareVersion == "0.3.186")
        #expect(degraded.reason == "Screen recovery mode is ready for firmware installation.")
        #expect(!states.contains(phase: .ready))
    }

    @Test
    func anIdentityEchoingAnotherSessionIsIgnoredUntilTheMatchingOneArrives() async throws {
        let connection = CDCConnectionDouble()
        connection.setIdentity { $0.wrongSessionEchoes = 1 }
        let transport = makeTransport([connection], helloAttemptInterval: .milliseconds(20))
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .ready) }
        // The second binding resends the same session ID, and only then does the device echo the correct identity.
        let binds = connection.bodies(at: .deviceBusiness)
        #expect(binds.count == 2)
        #expect(binds.first == binds.last)
        #expect(connection.openCount == 1)
    }

    @Test
    func anIdentityThatNeverMatchesOrAZeroTaskCapacityFailsTheHandshake() async throws {
        let scenarios: [(apply: (inout CDCConnectionDouble.Identity) -> Void, reason: String)] = [
            ({ $0.wrongSessionEchoes = 100 }, "did not confirm its session identity"),
            ({ $0.taskCapacity = 0 }, "zero task capacity"),
        ]
        for scenario in scenarios {
            let connection = CDCConnectionDouble()
            connection.setIdentity(scenario.apply)
            let transport = makeTransport([connection, CDCConnectionDouble()],
                                          helloAttemptInterval: .milliseconds(10))
            let states = CDCStateRecorder(stream: transport.connectionStates)
            await transport.start()

            let disconnect = try await waitForDisconnect(states)
            #expect(disconnect.reason?.contains(scenario.reason) == true)
            #expect(!states.contains(phase: .ready))
            await transport.stop()
        }
    }

    // MARK: - Discovery and idle

    @Test
    func discoveryTickReconnectsOnlyWhileThereIsNoConnection() async throws {
        let first = CDCConnectionDouble()
        let second = CDCConnectionDouble()
        let transport = makeTransport([first, second])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let written = first.writtenFrames.count
        await transport.discoveryTick()
        #expect(second.openCount == 0)
        #expect(first.writtenFrames.count == written)

        first.finish()
        try await screenLinkEventually { states.contains(phase: .ready, generation: 2) }
        #expect(second.openCount == 1)
    }

    @Test
    func aDeviceAttachedAfterStartAndAFailedOpenAreBothRetriedOnLaterTicks() async throws {
        let paths = MutablePaths()
        let failing = CDCConnectionDouble(openError: CDCConnectionDoubleError.writeFailed)
        let working = CDCConnectionDouble()
        let transport = makeTransport([failing, working], discoverPaths: { paths.get() })
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        try await screenLinkEventually { states.contains(phase: .disconnected) }
        #expect(states.latest { $0.phase == .disconnected }?.reason == "No CDC display serial device found.")

        paths.set(["/dev/cu.test0"])
        await transport.discoveryTick()
        try await screenLinkEventually { states.contains(phase: .failed) }

        await transport.discoveryTick()
        try await screenLinkEventually { states.contains(phase: .ready) }
        #expect(working.openCount == 1)
    }

    @Test
    func aConnectedIdleLinkStaysSilentPastTheOldKeepalivePeriod() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let written = connection.writtenFrames.count
        try await Task.sleep(for: .milliseconds(1300))

        #expect(connection.writtenFrames.count == written)
        #expect(states.latest { _ in true }?.phase == .ready)
        #expect(!states.contains(phase: .degraded))
    }

    // MARK: - Inbound dispatch

    @Test
    func framesAreDispatchedByAddressAcrossSplitAndCoalescedBytes() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let eventCount = events.observations.count
        @Sendable func navigation(_ task: UInt64) -> Data {
            var body = Data([
                USBDeviceBusinessType.navigationChange.rawValue,
                DisplayNavigationState.Page.detail.rawValue,
            ])
            body.append(USBBinaryCodec.uint64(task))
            body.append(USBBinaryCodec.uint64(3))
            return body
        }
        @Sendable func state(_ task: UInt64) -> ScreenInboundEvent {
            .navigationState(DisplayNavigationState(page: .detail, detailTaskID: task, viewedSnapshotNumber: 3))
        }

        connection.send(.deviceBusiness, navigation(7), chunks: 3)
        // Types with no handler in the device business yet, and the audio address of the original design: neither produces an inbound fact.
        connection.send(.deviceBusiness, Data([0x1b]))
        connection.send(.audio, Data([1, 2, 3]))

        try await screenLinkEventually { events.events.contains { $0 == state(7) } }
        try await Task.sleep(for: .milliseconds(30))
        #expect(events.observations.count == eventCount + 1)

        // A bad frame is discarded, and the next good frame is handled as usual.
        var corrupted = USBHDLCFrameCodec.encode(USBHDLCFrame(address: .deviceBusiness, body: navigation(9)))
        corrupted[4] ^= 0xFF
        connection.emit(corrupted)
        connection.send(.deviceBusiness, navigation(11))
        try await screenLinkEventually { events.events.contains { $0 == state(11) } }
        let tasks = events.events.compactMap { event -> UInt64? in
            if case .navigationState(let state) = event { return state.detailTaskID }
            return nil
        }
        #expect(tasks == [7, 11])
    }

    @Test
    func inputAndNavigationFramesReachTheHostAsInboundEvents() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)
        let eventCount = events.observations.count

        // Targeted KEY1 press: carries a task target, page context unknown.
        var report = Data([USBDeviceBusinessType.inputState.rawValue, 0x00, 0x01, 0x11, 0x00, 0x39, 0x05, 0x00, 0x00])
        report.append(USBBinaryCodec.uint64(42))
        report.append(USBBinaryCodec.uint64(2))
        connection.send(.deviceBusiness, report)
        var navigation = Data([USBDeviceBusinessType.navigationChange.rawValue, 1])
        navigation.append(USBBinaryCodec.uint64(42))
        navigation.append(USBBinaryCodec.uint64(2))
        connection.send(.deviceBusiness, navigation)
        // An input state that violates the contract is only logged.
        connection.send(.deviceBusiness, Data([USBDeviceBusinessType.inputState.rawValue, 0x00, 0x01, 0x11, 0x00, 0, 0, 0, 0]))

        try await screenLinkEventually { events.observations.count >= eventCount + 4 }
        try await Task.sleep(for: .milliseconds(30))
        let delivered = events.observations.dropFirst(eventCount)
        #expect(delivered.map(\.event) == [
            .physicalInput(ScreenInputEvent(
                kind: .key1Down, sequence: 0, sampleMilliseconds: 1337,
                target: USBInputReport.Target(taskID: 42, snapshotNumber: 2))),
            .joystickDirection(ScreenJoystickChange(direction: .center, sampleMilliseconds: 1337)),
            .hostScroll(HostScrollDirective(direction: .none, target: nil)),
            .navigationState(DisplayNavigationState(page: .detail, detailTaskID: 42, viewedSnapshotNumber: 2)),
        ])
        #expect(delivered.allSatisfy { $0.bindingGeneration == generation })

        // During maintenance there is no runtime session, so device input and navigation belong to no session.
        let maintenance = try await transport.acquireFirmwareUpdateSession()
        connection.send(.deviceBusiness, navigation)
        try await Task.sleep(for: .milliseconds(50))
        #expect(events.observations.count == eventCount + 4)
        await maintenance.release()
    }

    @Test
    func userActionsReachTheHostOnceAndTheOpenResultGoesBackOnTheDeviceAddress() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)
        let eventCount = events.observations.count
        let open = try USBSharedVectors.payload(named: "open_task42")

        // The device sends only once with no ACK: a retransmission of the same one is let through only once.
        connection.send(.deviceBusiness, open)
        connection.send(.deviceBusiness, open)
        // Submit carries a checked bitmap, going back to the previous question carries the question number; an operation that violates the contract is only logged.
        connection.send(.deviceBusiness, try USBSharedVectors.payload(named: "submit_choices_a_c"))
        connection.send(.deviceBusiness, try USBSharedVectors.payload(named: "previous_waiting_question"))
        connection.send(.deviceBusiness, Data([0x1d, 2, 7, 0, 0, 0, 42, 0, 0, 0, 0, 0, 0, 0]))
        try await screenLinkEventually { events.observations.count > eventCount }
        try await Task.sleep(for: .milliseconds(30))
        #expect(events.observations.dropFirst(eventCount).map(\.event) == [
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .openHostSession, taskID: 42, snapshotSequence: 2, operationNumber: 7)),
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .submitWaitingOption, taskID: 42, snapshotSequence: 2,
                waitingID: 55, choices: 0x05, operationNumber: 8)),
            .semanticInteraction(ScreenSemanticInteractionAction(
                kind: .previousQuestion, taskID: 42, snapshotSequence: 4,
                waitingID: 55, operationNumber: 10)),
        ])
        #expect(events.observations.last?.bindingGeneration == generation)

        // The device hands the joystick to the host only upon receiving success: the result goes back to the device with the original action, original operation number and task.
        let taken = USBUserActionResult(kind: .openHostSession, operationNumber: 7, taskID: 42, outcome: .succeeded)
        try await transport.sendUserActionResult(taken, expectedGeneration: generation)
        #expect(connection.bodies(at: .deviceBusiness).dropFirst() == [
            try USBSharedVectors.payload(named: "task42_taken"),
        ])

        // The Other dictation result is likewise written to the device via address 1.
        let other = USBOtherDictationResult(
            taskID: 42, waitingID: 55, optionID: 66, round: 3, status: .finalText, text: "\u{79BB}\u{7EBF}") // "offline" in Chinese
        try await transport.sendOtherDictationResult(other, expectedGeneration: generation)
        #expect(connection.bodies(at: .deviceBusiness).last ==
            (try USBSharedVectors.payload(named: "other_final_text")))

        // The result belongs only to the connection generation that received this operation.
        let written = connection.writtenFrames.count
        await #expect(throws: CDCTransportError.staleWrite) {
            try await transport.sendUserActionResult(
                taken, expectedGeneration: EndpointBindingGeneration(rawValue: generation.rawValue + 1))
        }
        #expect(connection.writtenFrames.count == written)
        await #expect(throws: CDCTransportError.staleWrite) {
            try await transport.sendOtherDictationResult(
                other, expectedGeneration: EndpointBindingGeneration(rawValue: generation.rawValue + 1))
        }
        #expect(connection.writtenFrames.count == written)

        // During maintenance there is no runtime session, so the user operations of the device belong to no session.
        let maintenance = try await transport.acquireFirmwareUpdateSession()
        var another = open
        another[2] = 9
        connection.send(.deviceBusiness, another)
        try await Task.sleep(for: .milliseconds(50))
        #expect(events.observations.count == eventCount + 3)
        await maintenance.release()
    }

    @Test
    func aReplyOnAddressFourCompletesTheMatchingLEDRequest() async throws {
        let connection = CDCConnectionDouble()
        connection.stopAnsweringDebugCommands()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let request = Task { try await transport.requestBoardLED(enabled: nil) }
        try await connection.waitUntil { $0.contains { $0.address == .debug } }
        let command = debugCommands(on: connection)[0]
        #expect(command.hasPrefix("SVDBG:LED STATUS "))

        // A reply with a mismatched target or request id cannot end this request.
        connection.send(.debug, Data("SVDBG:LED op=SET request=1 result=ESP_OK supported=1 enabled=1 gpio=44 active_low=1".utf8))
        try await Task.sleep(for: .milliseconds(30))
        connection.send(.debug, Data("SVDBG:LED op=STATUS request=\(command.split(separator: " ").last!) result=ESP_OK supported=1 enabled=0 gpio=44 active_low=1".utf8))

        let observation = try await request.value
        #expect(observation.enabled == false)
    }

    @Test
    func inspectionReadsIdentityPartitionsAndHealthFromControlMessagesAndResourcesFromText() async throws {
        let connection = CDCConnectionDouble()
        // Differs from the values of the address 4 lines `SVDBG:OTA_HEALTH` and `SVDBG:PART`: partition and health are taken only from control messages.
        connection.setIdentity {
            $0.runningPartition = "ota_0"
            $0.configuredPartition = "ota_0"
            $0.health = "pending_verify"
            $0.pendingVerify = true
            $0.recovered = true
            $0.lastInvalidPartition = "ota_1"
        }
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let device = try await transport.inspectCurrentDevice()
        try await transport.restartCurrentDevice()

        #expect(device.version == "0.3.186")
        #expect(device.applicationName == "slashvibe_dashboard")
        #expect(device.runningPartition == "ota_0")
        #expect(device.configuredPartition == "ota_0")
        #expect(device.health == ScreenFirmwareDeviceHealth(
            state: "pending_verify", pendingVerify: true, otaActive: nil,
            recovered: true, lastInvalidPartition: "ota_1"))
        #expect(device.elfSHA256 == String(repeating: "ab", count: 32))
        #expect(device.uiAssets?.bundleID == CDCConnectionDouble.bundleDigest)
        #expect(device.uiOTASlots?.map(\.slot) == ["ota_0", "ota_1"])
        // The text batch is sent first with `SVDBG:ID` as the closing line, and only then the two queries on address 2.
        #expect(debugCommands(on: connection).dropLast() == ["SVDBG:STATUS OTA", "SVDBG:ID"])
        #expect(connection.controlRequests().map(\.method).dropFirst(2)
            == ["maint.ota.inspect", "diag.firmware.read"])
        #expect(debugCommands(on: connection).last == "SVDBG:RESTART")
    }

    @Test
    func screenDebugInspectionSendsDiagnosticsBeforeTheTerminator() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let inspection = try await transport.inspectScreenDebug()

        #expect(debugCommands(on: connection) == [
            "SVDBG:STATUS OTA", "SVDBG:STATUS", "SVDBG:UI INPUT", "SVDBG:UI DEBUG", "SVDBG:UI STATUS",
            "SVDBG:HOSTLINK STATUS", "SVDBG:ID",
        ])
        #expect(inspection.uptimeMilliseconds == 123456)
    }

    @Test
    func recoveryInspectionUsesControlMessagesOnly() async throws {
        let connection = CDCConnectionDouble()
        connection.setIdentity {
            $0.mode = "recovery"
            $0.runningPartition = "factory"
            $0.configuredPartition = "factory"
            $0.health = "factory"
        }
        connection.stopAnsweringDebugCommands()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .degraded) }

        let device = try await transport.inspectCurrentDevice()

        #expect(debugCommands(on: connection).isEmpty)
        #expect(connection.controlRequests().map(\.method)
            == ["sys.protocol.hello", "maint.ota.inspect", "diag.firmware.read"])
        #expect(device.runningPartition == "factory")
        #expect(device.configuredPartition == "factory")
        #expect(device.health == ScreenFirmwareDeviceHealth(state: "factory", pendingVerify: false))
        #expect(device.uiAssets == nil)
        #expect(device.uiOTASlots == nil)
    }

    @Test
    func healthQueryIsASingleOTAInspection() async throws {
        let connection = CDCConnectionDouble()
        connection.setIdentity {
            $0.recovered = true
            $0.lastInvalidPartition = "ota_0"
        }
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let health = try await transport.queryRunningFirmwareHealth()

        #expect(connection.controlRequests().map(\.method)
            == ["sys.protocol.hello", "sys.protocol.list", "maint.ota.inspect"])
        #expect(debugCommands(on: connection).isEmpty)
        #expect(health == ScreenFirmwareHealthSnapshot(
            bindingGeneration: EndpointBindingGeneration(rawValue: 1), state: "valid", pendingVerify: false,
            runningPartition: "ota_1", configuredPartition: "ota_1", recoveryDetected: true))
    }

    @Test
    func batteryIsOneControlMessageToTheControllerAndItsReadCarriesTheSessionGeneration() async throws {
        let connection = CDCConnectionDouble()
        connection.advertiseControlMethods([("TX", USBTXBatteryControl.read.name)])
        connection.answerTXBattery(Self.batterySample)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let observation = try await transport.readTXBattery()

        let requests = connection.controlRequests()
        #expect(requests.map(\.method)
            == ["sys.protocol.hello", "sys.protocol.list", USBTXBatteryControl.read.name])
        #expect(requests.last?.target == "TX")
        #expect(observation == TXBatteryObservation(
            battery: Self.battery, bindingGeneration: EndpointBindingGeneration(rawValue: 1)))
    }

    @Test
    func batteryIsNotReadFromAFirmwareThatDoesNotAdvertiseTheMethod() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        await #expect(throws: ScreenDebugCommandError.unsupportedCapability) { try await transport.readTXBattery() }
        #expect(connection.controlRequests().map(\.method) == ["sys.protocol.hello", "sys.protocol.list"])
    }

    @Test(arguments: [
        ("device silent", nil, ScreenDebugCommandError.failed("status.battery.read was not answered.")),
        ("device replies with error", "unavailable", .failed("status.battery.read was rejected with unavailable.")),
    ])
    func aBatteryReadTheDeviceDoesNotCompleteFailsWithoutTouchingTheLink(
        _ label: String, errorCode: String?, error: ScreenDebugCommandError
    ) async throws {
        let connection = CDCConnectionDouble()
        connection.advertiseControlMethods([("TX", USBTXBatteryControl.read.name)])
        if let errorCode { connection.failTXBattery(with: errorCode) }
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        await #expect(throws: error, "\(label)") { try await transport.readTXBattery() }
        // Being unable to read the battery is the result of this one request: the connection stays as usual and other reads remain usable.
        #expect(states.latest { $0.phase == .ready }?.bindingGeneration == EndpointBindingGeneration(rawValue: 1))
        #expect(!states.values.contains { $0.phase == .disconnected })
    }

    @Test
    func aBatteryReplyOutsideTheLayoutIsReportedAsAFailedRead() async throws {
        let connection = CDCConnectionDouble()
        connection.advertiseControlMethods([("TX", USBTXBatteryControl.read.name)])
        // The measurement is valid but there is no percentage.
        connection.answerTXBattery(
            #"{"freshness":"fresh","valid":true,"charging":false,"external_power":false,"age_ms":0}"#)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        await #expect(throws: ScreenDebugCommandError.failed(
            "TX/status.battery.read returned fields outside the battery contract."
        )) { try await transport.readTXBattery() }
    }

    @Test
    func batteryAnnouncementsReachTheHostOnTheConnectionThatCarriedThem() async throws {
        let first = CDCConnectionDouble()
        first.stopAnsweringHello()
        let second = CDCConnectionDouble()
        let transport = makeTransport([first, second], helloAttemptInterval: .milliseconds(10))
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready, generation: 2) }

        // Two valid notifications; in between, one body that violates the contract and one notification for a different target.
        second.send(.controlMessage, Self.announcement(sequence: 1))
        second.send(.controlMessage, Data(
            #"{"id":0,"target":"TX","method":"status.battery.changed","seq":2,"event":{"freshness":"fresh","valid":true,"charging":false,"external_power":false,"age_ms":250}}"#.utf8))
        second.send(.controlMessage, Data(
            #"{"id":0,"target":"ESP32P4","method":"status.battery.changed","seq":3,"event":\#(Self.batterySample)}"#.utf8))
        second.send(.controlMessage, Self.announcement(sequence: 4), chunks: 3)

        try await screenLinkEventually { events.observations.count == 2 }
        try await Task.sleep(for: .milliseconds(50))
        let generation = EndpointBindingGeneration(rawValue: 2)
        #expect(events.observations == [
            ScreenInboundObservation(event: .txBattery(Self.battery), bindingGeneration: generation),
            ScreenInboundObservation(event: .txBattery(Self.battery), bindingGeneration: generation),
        ])
    }

    /// A battery notification sent by the device on address 2; `seq` increments within one connection.
    private static func announcement(sequence: UInt32) -> Data {
        Data(#"{"id":0,"target":"TX","method":"status.battery.changed","seq":\#(sequence),"event":\#(batterySample)}"#.utf8)
    }

    private static let batterySample =
        #"{"freshness":"fresh","valid":true,"percent":80,"charging":false,"external_power":false,"age_ms":250}"#
    private static let battery = USBTXBattery(
        freshness: .fresh, isValid: true, percent: 80,
        isCharging: false, hasExternalPower: false, ageMilliseconds: 250)

    @Test
    func aDeviceLeftStreamingIsReturnedToTheAgentMonitorWhenTheLinkComesUp() async throws {
        let connection = CDCConnectionDouble()
        // Closing CDC does not make the device leave streaming: the previous run left it streaming, and the device waits for the new connection in this mode.
        connection.simulateDisplayMode(.streaming)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let channels = CDCChannelRecorder(stream: transport.displayChannelStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        // The host voided the channel while the device was disconnected: the current channel is received before becoming ready again.
        #expect(channels.values == [.monitor])
        #expect(connection.controlRequests().map(\.method) == [
            "sys.protocol.hello", "sys.protocol.list",
            USBDisplayModeControl.read.name, USBDisplayModeControl.set.name])
        #expect(connection.simulatedDisplayMode == .agentMonitor)
    }

    @Test
    func aPluginDisplaySessionSwitchesTheDisplayModeAndReportsTheChannel() async throws {
        let connection = CDCConnectionDouble()
        connection.simulateDisplayMode(.agentMonitor)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let channels = CDCChannelRecorder(stream: transport.displayChannelStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let bulk = CDCBulkConnection()
        let runner = transport.makePluginDisplayRunner(bulkConnectionFactory: { bulk })

        try await runner.startSession()
        let jpeg = Data([0xFF, 0xD8, 0xFF, 0xD9])
        try await runner.submitFrame(jpeg: jpeg)
        try await screenLinkEventually { channels.values == [.monitor, .plugin] }
        await runner.stopSession()

        try await screenLinkEventually { channels.values == [.monitor, .plugin, .monitor] }
        #expect(bulk.writes.map { Data($0.dropFirst(16)) } == [jpeg])
        #expect(bulk.isClosed)
        #expect(connection.simulatedDisplayMode == .agentMonitor)
    }

    @Test
    func aRejectedDisplayModeSwitchLeavesTheChannelAlone() async throws {
        let connection = CDCConnectionDouble()
        connection.simulateDisplayMode(.agentMonitor)
        // A not-ready rejection when entering streaming is retried; only a persistent rejection leaves the channel unchanged.
        connection.failDisplayModeSets(with: "unavailable")
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let channels = CDCChannelRecorder(stream: transport.displayChannelStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let runner = transport.makePluginDisplayRunner(bulkConnectionFactory: { CDCBulkConnection() })

        await #expect(throws: PluginDisplaySessionError.displayMode(.rejected(code: "unavailable"))) {
            try await runner.startSession()
        }
        try await Task.sleep(for: .milliseconds(50))

        #expect(channels.values == [.monitor])
        #expect(connection.simulatedDisplayMode == .agentMonitor)
    }

    @Test
    func aDisplayModeTheDeviceDoesNotReportLeavesTheChannelUnknownWithoutBlockingTheLink() async throws {
        let connection = CDCConnectionDouble()
        connection.simulateDisplayMode(.agentMonitor)
        connection.silenceDisplayModeReads()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let channels = CDCChannelRecorder(stream: transport.displayChannelStates)
        await transport.start()
        defer { Task { await transport.stop() } }

        // A read-back failure is the result of this one request: the device business session becomes ready as usual and the channel stays unknown to the host.
        try await screenLinkEventually { states.contains(phase: .ready) }
        try await Task.sleep(for: .milliseconds(50))
        #expect(channels.values.isEmpty)
    }

    @Test
    func whileStreamingDeviceInputReachesThePluginInsteadOfTheHost() async throws {
        let connection = CDCConnectionDouble()
        connection.simulateDisplayMode(.agentMonitor)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        let pluginInputs = CDCPluginInputRecorder(stream: transport.pluginInputEvents)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let runner = transport.makePluginDisplayRunner(bulkConnectionFactory: { CDCBulkConnection() })

        // While the dashboard page is shown, keys and joystick go into the host's inbound event stream as usual.
        let baseline = events.observations.count
        connection.send(.deviceBusiness, Self.inputBody(keys: .key2, direction: .up, sample: 10))
        try await screenLinkEventually { events.observations.count > baseline + 2 }
        #expect(pluginInputs.values.isEmpty)

        // Entering and leaving streaming each invalidate the host's input state once; keys and joystick in between do not enter the host's inbound event stream.
        let beforeStreaming = events.observations.count
        try await runner.startSession()
        // During streaming the device's dashboard page does not consume input: the first report rebuilds the baseline, and afterwards KEY1 and
        // the right push belong to the plugin. A KEY2 release not reported during streaming is not replayed.
        connection.send(.deviceBusiness, Self.inputBody(keys: [], direction: .center, sample: 20))
        connection.send(.deviceBusiness, Self.inputBody(keys: .key1, direction: .right, sample: 30))
        try await screenLinkEventually { pluginInputs.values.count == 4 }
        await runner.stopSession()
        // After returning to the dashboard page, input goes into the host's inbound event stream again.
        connection.send(.deviceBusiness, Self.inputBody(keys: [], direction: .center, sample: 40))
        try await screenLinkEventually { events.observations.count >= beforeStreaming + 4 }
        try await Task.sleep(for: .milliseconds(30))

        #expect(events.observations.dropFirst(beforeStreaming).map(\.event) == [
            .inputStateInvalidated,
            .inputStateInvalidated,
            .joystickDirection(ScreenJoystickChange(direction: .center, sampleMilliseconds: 40)),
            .hostScroll(HostScrollDirective(direction: .none, target: nil)),
        ])
        #expect(pluginInputs.values.map(\.kind) == [.reset, .joystickDirection, .key, .joystickDirection])
        #expect(pluginInputs.values.map(\.element) == [0, 0, 1, 0])
        #expect(pluginInputs.values.map(\.value) == [0, 0, 1, 2])
        #expect(pluginInputs.values.map(\.eventID) == [1, 2, 3, 4])
        #expect(pluginInputs.values.map(\.sampledMilliseconds) == [0, 20, 30, 30])
    }

    @Test
    func key4RaisesASourceSwitchRequestInBothDisplayModes() async throws {
        let connection = CDCConnectionDouble()
        connection.simulateDisplayMode(.agentMonitor)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let events = CDCEventRecorder(stream: transport.inboundEvents)
        let pluginInputs = CDCPluginInputRecorder(stream: transport.pluginInputEvents)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let runner = transport.makePluginDisplayRunner(bulkConnectionFactory: { CDCBulkConnection() })

        // Built-in source: a KEY4 press produces one switch request.
        connection.send(.deviceBusiness, Self.inputBody(keys: .key4, direction: .center, sample: 10))
        try await screenLinkEventually { events.sourceSwitchSamples.count == 1 }
        #expect(events.sourceSwitchSamples == [10])

        // Plugin screen: the same key still produces a switch request, the key itself is not sent to the plugin; the release no longer produces a request.
        try await runner.startSession()
        connection.send(.deviceBusiness, Self.inputBody(keys: [], direction: .center, sample: 20))
        connection.send(.deviceBusiness, Self.inputBody(keys: .key4, direction: .center, sample: 30))
        try await screenLinkEventually { events.sourceSwitchSamples.count == 2 }
        try await Task.sleep(for: .milliseconds(30))
        #expect(events.sourceSwitchSamples == [10, 30])
        // Entering streaming first sends a reset; the first report rebuilds the baseline and produces one joystick direction. KEY4 does not enter the plugin.
        #expect(pluginInputs.values.map(\.kind) == [.reset, .joystickDirection])
        await runner.stopSession()
    }

    /// Input state change on address 1: the keys currently held, the joystick direction and the sampling time.
    private static func inputBody(
        keys: USBInputReport.Keys, direction: ScreenJoystickDirection, sample: UInt32
    ) -> Data {
        var body = Data([
            USBDeviceBusinessType.inputState.rawValue, 0x00,
            keys.rawValue | (direction.rawValue << 4), keys.rawValue, 0x00,
        ])
        body.append(USBBinaryCodec.uint32(sample))
        return body
    }

    @Test(arguments: [
        (
            "device silent", CDCConnectionDoubleAction.silentControlQueries,
            ScreenFirmwareDeviceInspectionError.responseTimeout
        ),
        (
            "device replies with error", .failingControlQueries("unavailable"),
            .writeFailed("maint.ota.inspect was rejected with unavailable.")
        ),
        (
            "ok member violates contract", .malformedFirmwareIdentity,
            .writeFailed("diag.firmware.read returned fields outside the firmware contract.")
        ),
    ])
    func inspectionReportsControlQueryFailures(
        _ label: String,
        action: CDCConnectionDoubleAction,
        error: ScreenFirmwareDeviceInspectionError
    ) async throws {
        let connection = CDCConnectionDouble()
        action.apply(to: connection)
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        await #expect(throws: error, "\(label)") { try await transport.inspectCurrentDevice() }
    }

    @Test
    func inspectionReportsADroppedConnectionAsABindingChange() async throws {
        let first = CDCConnectionDouble()
        first.stopAnsweringControlQueries()
        let second = CDCConnectionDouble()
        let transport = makeTransport([first, second])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let inspection = Task { try await transport.inspectCurrentDevice() }
        try await first.waitUntil {
            $0.contains { frame in
                frame.address == .controlMessage
                    && String(decoding: frame.body, as: UTF8.self).contains("maint.ota.inspect")
            }
        }
        first.finish()

        await #expect(throws: ScreenFirmwareDeviceInspectionError.bindingChanged) {
            try await inspection.value
        }
    }

    // MARK: - Outbound

    @Test
    func settingsReadAndApplyUseTheControlMessages() async throws {
        let connection = CDCConnectionDouble()
        connection.advertiseControlMethods([
            (USBControlMessageTarget.screen.rawValue, USBScreenSettingsControl.read.name),
            (USBControlMessageTarget.screen.rawValue, USBScreenSettingsControl.apply.name),
        ])
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let settings = CDCSettingsRecorder(stream: transport.settingsResponses)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        #expect(states.latest { $0.phase == .ready }?.deviceInfo?.supportsConfigSyncV2 == true)

        try await transport.sendSettingsCommand(ScreenSettingsCommand(
            kind: .getSnapshot,
            requestID: 11,
            values: .wireDefaults
        ))
        try await screenLinkEventually { settings.values.count == 1 }
        let read = try #require(settings.values.first)
        #expect(read.kind == .snapshot)
        #expect(read.status == .ok)
        #expect(read.requestID == 11)
        #expect(read.authoritativeSnapshot.revision == 3)
        #expect(read.authoritativeSnapshot.values == ScreenSettingsValues(
            joystickOrientation: .rotateLeft90,
            brightnessPercent: 60,
            soundEffectsEnabled: true,
            startupSoundEnabled: false,
            startupPreset: .mac
        ))

        try await transport.sendSettingsCommand(ScreenSettingsCommand(
            kind: .applyPatch,
            requestID: 12,
            expectedRevision: 3,
            fieldMask: [.brightness, .startupSound],
            values: ScreenSettingsValues(
                joystickOrientation: .normal,
                brightnessPercent: 70,
                soundEffectsEnabled: false,
                startupSoundEnabled: true,
                startupPreset: .ps5
            )
        ))
        try await screenLinkEventually { settings.values.count == 2 }
        let patch = try #require(settings.values.last)
        #expect(patch.kind == .patchResult)
        #expect(patch.status == .ok)
        #expect(patch.requestID == 12)

        let requests = connection.controlRequests()
        #expect(requests.map(\.method) == [
            "sys.protocol.hello", "sys.protocol.list", "settings.screen.read", "settings.screen.apply",
        ])
        #expect(requests[2].args == .object([:]))
        #expect(requests[3].args == .object([
            "expected_revision": .number(3),
            "changes": .object([
                "brightness_percent": .number(70),
                "startup_sound_enabled": .bool(true),
            ]),
        ]))
    }

    @Test
    func aConflictingApplyReadsTheAuthoritativeSnapshotBeforeReporting() async throws {
        let connection = CDCConnectionDouble()
        connection.advertiseControlMethods([
            (USBControlMessageTarget.screen.rawValue, USBScreenSettingsControl.read.name),
            (USBControlMessageTarget.screen.rawValue, USBScreenSettingsControl.apply.name),
        ])
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let settings = CDCSettingsRecorder(stream: transport.settingsResponses)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        connection.setSettingsRevision(12)
        connection.failNextSettingsApply(code: "conflict", revision: 12)
        try await transport.sendSettingsCommand(ScreenSettingsCommand(
            kind: .applyPatch,
            requestID: 21,
            expectedRevision: 3,
            fieldMask: [.brightness],
            values: ScreenSettingsValues(
                joystickOrientation: .normal,
                brightnessPercent: 70,
                soundEffectsEnabled: false,
                startupSoundEnabled: false,
                startupPreset: .ps5
            )
        ))
        try await screenLinkEventually { settings.values.count == 1 }
        let response = try #require(settings.values.first)
        #expect(response.kind == .patchResult)
        #expect(response.status == .revisionConflict)
        #expect(response.requestID == 21)
        #expect(response.detail == 12)
        #expect(response.authoritativeSnapshot.revision == 12)

        let requests = connection.controlRequests()
        #expect(Array(requests.map(\.method).suffix(2)) == [
            "settings.screen.apply", "settings.screen.read",
        ])
    }

    @Test
    func soundAssetUploadUsesTheAddressOneTransactionAndWaitsForItsResult() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let pcm = Data((0..<600).map { UInt8($0 % 251) })
        try await transport.uploadSoundAsset(slot: .ready, pcm: pcm, requestID: 9)

        let bodies = connection.bodies(at: .deviceBusiness)
        let begin = try #require(bodies.first { $0.first == 0x34 })
        #expect(Array(begin.prefix(10)) == [
            0x34, 0x02, 0x09, 0x00, 0x00, 0x00, 0x58, 0x02, 0x00, 0x00,
        ])
        #expect(Data(begin.suffix(32)) == Data(SHA256.hash(data: pcm)))

        let dataFrames = bodies.filter { $0.first == 0x35 }
        #expect(dataFrames.count == 2)
        #expect(dataFrames[0].count == 10 + 512)
        #expect(Array(dataFrames[0].prefix(10)) == [
            0x35, 0x02, 0x09, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00,
        ])
        #expect(Data(dataFrames[0].dropFirst(10)) == Data(pcm.prefix(512)))
        #expect(Array(dataFrames[1].prefix(10)) == [
            0x35, 0x02, 0x09, 0x00, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00,
        ])
        #expect(Data(dataFrames[1].dropFirst(10)) == Data(pcm.dropFirst(512)))

        let end = try #require(bodies.last(where: { $0.first == 0x36 }))
        #expect(Array(end) == [0x36, 0x02, 0x09, 0x00, 0x00, 0x00])
    }

    @Test
    func aRejectedSoundAssetUploadReportsTheDeviceCode() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        connection.failNextSoundAsset(errorCode: 0x103)
        await #expect(throws: CDCTransportError.soundAssetFailed(0x103)) {
            try await transport.uploadSoundAsset(
                slot: .startup,
                pcm: Data(repeating: 0x11, count: 4),
                requestID: 10
            )
        }
    }

    @Test
    func clearingASoundAssetWaitsForItsResult() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        try await transport.clearSoundAsset(slot: .attention, requestID: 11)
        #expect(connection.bodies(at: .deviceBusiness).last == Data([
            0x37, 0x01, 0x0B, 0x00, 0x00, 0x00,
        ]))

        connection.failNextSoundAsset(errorCode: 0x104)
        await #expect(throws: CDCTransportError.soundAssetFailed(0x104)) {
            try await transport.clearSoundAsset(slot: .attention, requestID: 12)
        }
    }

    @Test
    func aDisconnectEndsAnInFlightSoundAssetUpload() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        connection.stopAnsweringSoundAssets()
        let upload = Task {
            try await transport.uploadSoundAsset(
                slot: .error,
                pcm: Data(repeating: 0x22, count: 4),
                requestID: 13
            )
        }
        try await connection.waitUntil { frames in
            frames.contains { $0.address == .deviceBusiness && $0.body.first == 0x36 }
        }
        await transport.stop()
        await #expect(throws: CDCTransportError.notConnected) {
            try await upload.value
        }
    }

    @Test
    func hostDisplayStateIsTheFiveByteBusinessBodyAndWaitsForNoAcknowledgement() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)

        try await transport.sendHostDisplayState(.asleep, expectedGeneration: generation)
        try await transport.sendHostDisplayState(.awake, expectedGeneration: generation)

        // Byte-for-byte identical to the upstream sample: type, version, status, two reserved zeros.
        #expect(Array(connection.bodies(at: .deviceBusiness).suffix(2)) == [
            CDCHex.data("3301000000"), CDCHex.data("3301010000"),
        ])
        await #expect(throws: CDCTransportError.staleWrite) {
            try await transport.sendHostDisplayState(.awake, expectedGeneration: .init(rawValue: generation.rawValue &+ 1))
        }
        #expect(connection.bodies(at: .deviceBusiness).count == 3)
    }

    @Test
    func recordingStateIsTheSevenByteBusinessBodyAndWaitsForNoAcknowledgement() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)
        let bodiesBefore = connection.bodies(at: .deviceBusiness).count

        try await transport.sendRecordingState(
            USBRecordingState(phase: .started, round: 42), expectedGeneration: generation)
        try await transport.sendRecordingState(
            USBRecordingState(phase: .stopped, round: 42), expectedGeneration: generation)

        // Byte-for-byte identical to the address 1 sample : type, version, phase, little-endian round.
        #expect(Array(connection.bodies(at: .deviceBusiness).suffix(2)) == [
            CDCHex.data("2a01012a000000"), CDCHex.data("2a01022a000000"),
        ])
        await #expect(throws: CDCTransportError.staleWrite) {
            try await transport.sendRecordingState(
                USBRecordingState(phase: .stopped, round: 42),
                expectedGeneration: .init(rawValue: generation.rawValue &+ 1))
        }
        #expect(connection.bodies(at: .deviceBusiness).count == bodiesBefore + 2)
    }

    @Test
    func theControlMessageSessionSurvivesAMaintenanceHandoff() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }

        let session = try await transport.acquireFirmwareUpdateSession()
        try await screenLinkEventually { states.contains(phase: .degraded, generation: 2) }
        await session.release()

        try await screenLinkEventually { states.contains(phase: .ready, generation: 3) }
        // The serial port was not disconnected, so the device-side control message session was not reset either: hello is not resent and the request id keeps increasing.
        let control = connection.controlRequests()
        #expect(control.map(\.method) == ["sys.protocol.hello", "sys.protocol.list", "sys.protocol.list"])
        #expect(control.map(\.id) == [1, 2, 3])
        #expect(connection.bodies(at: .deviceBusiness).filter { $0.first == USBDeviceSession.bindType }.count == 2)
        #expect(connection.openCount == 1)
    }

    // MARK: - Snapshot

    @Test
    func fragmentsGoOutInOrderAndTheCommittedResultCarriesTheSessionGeneration() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let results = CDCResultRecorder(stream: transport.snapshotResults)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)
        let context = try #require(transport.currentProjectionContext(expectedGeneration: generation))
        #expect(context.deviceInfo.taskCapacity == 16)

        let transaction = try snapshotTransaction(number: 5, reply: String(repeating: "x", count: 600))
        let frames = USBSnapshotFragmenter.makeFrames(for: transaction)
        #expect(frames.count == 3)
        #expect(await transport.publishProjection(frames, context: context) == .submitted)

        // On the wire each fragment is the type number plus a 16-byte fragment header plus fragment data, arriving in fragment order.
        let written = connection.bodies(at: .deviceBusiness).filter {
            $0.first == USBDeviceBusinessType.snapshotFragment.rawValue
        }
        #expect(written == frames.map { Data([USBDeviceBusinessType.snapshotFragment.rawValue]) + $0.payload })
        try await screenLinkEventually { results.values.count == 1 }
        #expect(results.values == [DisplaySnapshotResult(
            result: USBSnapshotResult(
                snapshotNumber: 5,
                outcome: .committed(version: 1, digest: transaction.resultDigest, duplicate: false)),
            bindingGeneration: generation)])
    }

    @Test
    func publishingOutsideTheCurrentSessionWritesNothing() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)
        let context = try #require(transport.currentProjectionContext(expectedGeneration: generation))
        let frames = USBSnapshotFragmenter.makeFrames(for: try snapshotTransaction(number: 1))
        let other = USBSnapshotFragmenter.makeFrames(for: try snapshotTransaction(number: 2))
        let stale = CDCProjectionContext(
            binding: CDCSessionBinding(
                source: context.binding.source, sessionID: context.binding.sessionID,
                generation: context.binding.generation + 1),
            deviceInfo: context.deviceInfo)

        #expect(await transport.publishProjection(frames, context: stale) == .superseded)
        // A batch of fragments must belong to the same snapshot.
        #expect(await transport.publishProjection([frames[0], other[0]], context: context) == .rejected)
        // After a maintenance takeover, all runtime writes are voided.
        let maintenance = try await transport.acquireFirmwareUpdateSession()
        #expect(await transport.publishProjection(frames, context: context) == .superseded)
        await maintenance.release()
        #expect(connection.bodies(at: .deviceBusiness).filter {
            $0.first == USBDeviceBusinessType.snapshotFragment.rawValue
        }.isEmpty)
    }

    @Test
    func onlyWellFormedResultsOfTheCurrentSessionAreForwarded() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        let results = CDCResultRecorder(stream: transport.snapshotResults)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)

        var committed = Data([USBDeviceBusinessType.snapshotCommitted.rawValue])
        committed += USBBinaryCodec.uint64(77)
        committed += USBBinaryCodec.uint32(1)
        committed += USBBinaryCodec.uint32(0x1234)
        committed += Data([0])
        var rejected = Data([USBDeviceBusinessType.snapshotRejected.rawValue])
        rejected += USBBinaryCodec.uint64(78)
        rejected += Data([USBSnapshotRejectReason.baselineMismatch])
        // A result with a mismatched length is not delivered; a structurally complete result is forwarded with the current generation.
        connection.send(.deviceBusiness, committed.dropLast())
        connection.send(.deviceBusiness, rejected, chunks: 2)
        try await screenLinkEventually { results.values.count == 1 }
        #expect(results.values == [DisplaySnapshotResult(
            result: USBSnapshotResult(snapshotNumber: 78, outcome: .rejected(reason: USBSnapshotRejectReason.baselineMismatch)),
            bindingGeneration: generation)])

        // During maintenance there is no runtime session, so the result belongs to no in-flight snapshot.
        let maintenance = try await transport.acquireFirmwareUpdateSession()
        connection.send(.deviceBusiness, committed)
        try await Task.sleep(for: .milliseconds(50))
        #expect(results.values.count == 1)
        await maintenance.release()
    }

    @Test
    func aLostResultLeadsToOneIdenticalResendAndThenTheLatestDelta() async throws {
        let connection = CDCConnectionDouble()
        let transport = makeTransport([connection])
        let states = CDCStateRecorder(stream: transport.connectionStates)
        await transport.start()
        defer { Task { await transport.stop() } }
        try await screenLinkEventually { states.contains(phase: .ready) }
        let generation = try #require(states.latest { $0.phase == .ready }?.bindingGeneration)
        let publisher = DeviceRuntimeIPCProjectionPublisher(transport: CDCProjectionTransport(transport: transport))
        let commits = CDCCommitRecorder(stream: publisher.commits)

        // The device stays silent on the first snapshot; when there is new content to send it is resent as is once, and after the device returns the acknowledgement the latest content is sent as a delta.
        connection.withholdSnapshotReplies(1)
        #expect(await Self.publish(publisher, sequence: 1, elapsed: 1, generation: generation) == .submitted)
        #expect(await Self.publish(publisher, sequence: 2, elapsed: 2, generation: generation) == .submitted)
        try await screenLinkEventually { commits.appliedSequences == [1, 2] }

        let written = connection.bodies(at: .deviceBusiness).filter {
            $0.first == USBDeviceBusinessType.snapshotFragment.rawValue
        }
        #expect(written.count == 3)
        #expect(written[1] == written[0])
        // The third fragment is a delta: only the elapsed-time field changed.
        let delta = written[2].dropFirst(1 + USBSnapshotFragmenter.headerLength)
        #expect(delta[delta.startIndex + 1] == USBSnapshotTransactionMode.delta.rawValue)
    }

    private static func publish(
        _ publisher: DeviceRuntimeIPCProjectionPublisher,
        sequence: UInt64,
        elapsed: Int,
        generation: EndpointBindingGeneration
    ) async -> DisplayProjectionReceipt {
        await publisher.publish(DisplayProjectionEnvelope(
            target: LogicalEndpointID(rawValue: "primary-screen"),
            bindingGeneration: generation,
            snapshot: DisplaySnapshot(
                sequence: sequence, mode: .multiTaskBoard,
                taskBoard: TaskBoardSnapshot(
                    cards: [TaskCardSnapshot(
                        id: "session-a", provider: .claudeCode, title: "\u{4EFB}\u{52A1}", boardState: .run, progressText: "", // title "task" in Chinese
                        elapsedSeconds: elapsed)],
                    selectedCardID: "session-a"),
                generatedAt: Date(timeIntervalSince1970: 0))))
    }

    private func snapshotTransaction(number: UInt64, reply: String = "") throws -> USBSnapshotTransaction {
        try #require(try USBSnapshotCodec().makeTransaction(
            snapshot: DisplaySnapshot(
                sequence: number, mode: .multiTaskBoard,
                taskBoard: TaskBoardSnapshot(cards: [TaskCardSnapshot(
                    id: "session-a", provider: .claudeCode, title: "\u{4EFB}\u{52A1}", boardState: .run, progressText: "", // title "task" in Chinese
                    replyText: reply, elapsedSeconds: 1)])),
            previous: nil, snapshotNumber: number, taskCapacity: 16))
    }

    // MARK: - Helpers

    private func makeTransport(
        _ connections: [any CDCConnection],
        helloAttemptInterval: Duration = .milliseconds(500),
        discoverPaths: @escaping @Sendable () -> [String] = { ["/dev/cu.test0"] }
    ) -> CDCTransport {
        let factory = CDCConnectionFactory(connections)
        return CDCTransport(
            firmwareInspectionTimeout: .milliseconds(200),
            helloAttemptInterval: helloAttemptInterval,
            discoverPaths: discoverPaths,
            makeConnection: { _ in factory.next() })
    }

    private func debugCommands(on connection: CDCConnectionDouble) -> [String] {
        connection.bodies(at: .debug).map { String(decoding: $0, as: UTF8.self) }
    }

    /// Wait for the disconnected state after a handshake failure and return it.
    private func waitForDisconnect(_ states: CDCStateRecorder) async throws -> ScreenConnectionState {
        try await screenLinkEventually {
            states.latest { $0.phase == .disconnected }?.reason?.hasPrefix("Screen handshake timed out") == true
        }
        return try #require(states.latest { $0.phase == .disconnected })
    }
}

private final class MutablePaths: @unchecked Sendable {
    private let lock = NSLock()
    private var paths: [String] = []

    func set(_ paths: [String]) {
        lock.withLock { self.paths = paths }
    }

    func get() -> [String] {
        lock.withLock { paths }
    }
}
