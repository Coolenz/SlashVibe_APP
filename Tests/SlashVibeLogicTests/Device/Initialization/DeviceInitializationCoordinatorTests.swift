import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication
import Testing

@Suite
struct DeviceInitializationCoordinatorTests {
    @Test
    func combinedInitializationRequiresEvidenceAndReleasesReservation() async throws {
        let session = InitializationSessionDouble()
        let (coordinator, screen) = makeCoordinator(session)
        try await coordinator.initialize()
        #expect(await coordinator.snapshot().phase == .succeeded)
        #expect(await session.starts == 1)
        #expect(await session.polls == 1)
        #expect(await session.releases == 1)
        #expect(try await screen.withPeripheralMaintenance { true })
    }

    @Test(arguments: [30, 15, -1])
    func customRangeNeedsMatchingEchoAndCompletion(_ echo: Int) async throws {
        let session = InitializationSessionDouble(customRangeSupported: true, echoedRange: echo < 0 ? nil : echo)
        let (coordinator, _) = makeCoordinator(session)
        let range = try DeviceHallRange(millivolts: 30)
        try await coordinator.initialize(hallRange: range)
        #expect(await session.requestedRange == range)
        #expect(await coordinator.snapshot().requestedHallRange == range)
        #expect(await coordinator.snapshot().phase == (echo == 30 ? .succeeded : .outcomeUnknown))
        #expect(await session.starts == 1)
        #expect(await session.releases == 1)
    }

    @Test func customRangeOnOldTXDoesNotStart() async throws {
        let session = InitializationSessionDouble()
        let (coordinator, _) = makeCoordinator(session)
        try await coordinator.initialize(hallRange: DeviceHallRange(millivolts: 30))
        #expect(await coordinator.snapshot().failure == .unsupportedHallRange)
        #expect(await session.starts == 0)
        #expect(await session.releases == 1)
    }

    @Test func matchingRangeEchoWhileRunningIsNotSuccess() async throws {
        let session = InitializationSessionDouble(alwaysRunning: true, customRangeSupported: true, echoedRange: 30)
        let (coordinator, _) = makeCoordinator(session, timeout: .milliseconds(20))
        try await coordinator.initialize(hallRange: DeviceHallRange(millivolts: 30))
        #expect(await coordinator.snapshot().phase == .timedOut)
        #expect(await session.starts == 1)
    }

    /// Checks read-only capability and does not start initialization; a check timeout likewise must not imply it has started.
    @Test func inspectionNeverStartsInitialization() async throws {
        let session = InitializationSessionDouble()
        let (coordinator, _) = makeCoordinator(session)
        try await coordinator.checkDevice()
        #expect(await coordinator.snapshot().phase == .idle)
        #expect(await coordinator.snapshot().capabilities != nil)
        #expect(await session.starts == 0)
        #expect(await session.releases == 1)

        let failingSession = InitializationSessionDouble(inspectionFailure: .timeout)
        let (failing, _) = makeCoordinator(failingSession)
        try await failing.checkDevice()
        #expect(await failing.snapshot().phase == .failed)
        #expect(await failing.snapshot().failure == .timeout)
        #expect(await failingSession.starts == 0)
        #expect(await failingSession.releases == 1)
    }

    @Test func unsupportedFirmwareCannotStart() async throws {
        let session = InitializationSessionDouble(supported: false)
        let (coordinator, _) = makeCoordinator(session)
        try await coordinator.initialize()
        #expect(await coordinator.snapshot().failure == .unsupportedFirmware(0x0101006F))
        #expect(await session.starts == 0)
        #expect(await session.releases == 1)
    }

    @Test(arguments: [DeviceInitializationError.disconnected, .timeout, .invalidResponse, .rejected("busy")])
    func uncertainStartIsNeverRepeated(_ failure: DeviceInitializationError) async throws {
        let session = InitializationSessionDouble(startFailure: failure)
        let (coordinator, screen) = makeCoordinator(session)
        try await coordinator.initialize()
        let result = await coordinator.snapshot()
        #expect(result.phase == (failure == .timeout ? .timedOut : failure == .rejected("busy") ? .failed : .outcomeUnknown))
        #expect(result.failure == failure)
        #expect(await session.starts == 1)
        #expect(await session.polls == 0)
        #expect(await session.releases == 1)
        #expect(try await screen.withPeripheralMaintenance { true })
    }

    @Test func queuedIsNotSuccessAndDuplicateClickIsRejected() async throws {
        let session = InitializationSessionDouble(holdPolling: true)
        let (coordinator, screen) = makeCoordinator(session)
        let task = Task { try await coordinator.initialize() }
        try await waitForStart(session)
        #expect(await coordinator.snapshot().phase == .running)
        await #expect(throws: DeviceInitializationError.busy) { try await coordinator.initialize() }
        await #expect(throws: DeviceFirmwareUpdateError.busy) { try await screen.withPeripheralMaintenance {} }
        task.cancel()
        try await task.value
        #expect(await session.starts == 1)
        #expect(await coordinator.snapshot().phase == .outcomeUnknown)
        #expect(await session.releases == 1)
        #expect(try await screen.withPeripheralMaintenance { true })
    }

    @Test func pendingRecordingAndActivationBlockBeforeAcquiringCDC() async throws {
        for activation in [false, true] {
            let session = InitializationSessionDouble()
            let (coordinator, _) = makeCoordinator(session, voiceBusy: !activation, activationBlocked: activation)
            try await coordinator.initialize()
            #expect(await coordinator.snapshot().failure == (activation ? .unresolvedActivation : .busy))
            #expect(await session.inspections == 0)
            #expect(await session.starts == 0)
            #expect(await session.releases == 0)
        }
    }

    @Test func pollingHasAnOverallDeadlineAndReleases() async throws {
        let session = InitializationSessionDouble(alwaysRunning: true)
        let (coordinator, screen) = makeCoordinator(session, timeout: .milliseconds(20))
        try await coordinator.initialize()
        #expect(await coordinator.snapshot().phase == .timedOut)
        #expect(await session.starts == 1)
        #expect(await session.releases == 1)
        #expect(try await screen.withPeripheralMaintenance { true })
    }

    /// Completion needs both sides confirmed, no active transaction, no failures or bridging errors, result=OK; missing any one is not success.
    @Test(arguments: ["rxOnly", "txOnly", "active", "failure", "bridge", "result"])
    func incompleteOrContradictoryCompletionEvidenceIsNotSuccess(defect: String) throws {
        switch defect {
        case "rxOnly", "txOnly":
            let status = pairStatus(rx: defect == "rxOnly", tx: defect == "txOnly")
            #expect(throws: DeviceInitializationError.invalidResponse) {
                try DeviceInitializationCoordinator.completed(status)
            }
        default:
            let status = DevicePairingStatus(state: .complete, active: defect == "active",
                rxConfirmed: true, txConfirmed: true, failure: defect == "failure" ? .peer : .none,
                bridgeError: defect == "bridge" ? 3 : 0, queueDrops: 0, elapsedMilliseconds: 1100,
                result: defect == "result" ? "ESP_FAIL" : "ESP_OK")
            #expect(throws: DeviceInitializationError.self) {
                try DeviceInitializationCoordinator.completed(status)
            }
        }
    }

    private func waitForStart(_ session: InitializationSessionDouble) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await session.starts == 0 {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }

    private func makeCoordinator(_ session: InitializationSessionDouble, voiceBusy: Bool = false,
                                 activationBlocked: Bool = false, timeout: Duration = .seconds(35)) -> (DeviceInitializationCoordinator, ScreenFirmwareUpdateCoordinator) {
        let screen = ScreenFirmwareUpdateCoordinator(transfer: InitializationUnusedFirmwarePorts(),
            deviceInspector: InitializationUnusedFirmwarePorts(), activationJournal: InitializationEmptyJournal())
        return (DeviceInitializationCoordinator(screen: screen, provider: InitializationStarterDouble(session: session),
            validateActivation: { if activationBlocked { throw DeviceInitializationError.unresolvedActivation } },
            isVoiceBusy: { voiceBusy }, timeout: timeout, pollInterval: .milliseconds(1)), screen)
    }
}

private func pairStatus(rx: Bool = true, tx: Bool = true, running: Bool = false, echoedRange: Int? = nil) -> DevicePairingStatus {
    .init(state: running ? .running : .complete, active: running, rxConfirmed: rx, txConfirmed: tx,
          failure: .none, bridgeError: 0, queueDrops: 7, elapsedMilliseconds: 1100, result: "ESP_OK", requestedHallRangeMillivolts: echoedRange)
}

private struct InitializationStarterDouble: DeviceInitializationSessionStarter {
    let session: InitializationSessionDouble
    func acquire() async throws -> any DeviceInitializationSession { session }
}

actor InitializationSessionDouble: DeviceInitializationSession {
    let supported: Bool
    let inspectionFailure: DeviceInitializationError?
    let startFailure: DeviceInitializationError?
    let holdPolling: Bool
    let alwaysRunning: Bool
    let customRangeSupported: Bool
    let echoedRange: Int?
    var requestedRange: DeviceHallRange?
    var starts = 0
    var polls = 0
    var releases = 0
    var inspections = 0
    init(supported: Bool = true, inspectionFailure: DeviceInitializationError? = nil,
         startFailure: DeviceInitializationError? = nil, holdPolling: Bool = false, alwaysRunning: Bool = false,
         customRangeSupported: Bool = false, echoedRange: Int? = nil) {
        self.customRangeSupported = customRangeSupported; self.echoedRange = echoedRange
        self.supported = supported; self.startFailure = startFailure
        self.inspectionFailure = inspectionFailure
        self.holdPolling = holdPolling; self.alwaysRunning = alwaysRunning
    }
    func inspect() throws -> DeviceInitializationCapabilities {
        inspections += 1
        if let inspectionFailure { throw inspectionFailure }
        return .init(txRevision: 0x0101006F, supportsCombinedInitialization: supported, supportsCustomHallRange: customRangeSupported)
    }
    func preflight() {}
    func start(hallRange: DeviceHallRange, timeout: Duration) throws {
        requestedRange = hallRange
        starts += 1
        if let startFailure { throw startFailure }
    }
    func poll(timeout: Duration) async throws -> DevicePairingStatus {
        polls += 1
        if holdPolling { try await Task.sleep(for: .seconds(30)) }
        return pairStatus(running: alwaysRunning, echoedRange: echoedRange)
    }
    func release() { releases += 1 }
}

struct InitializationUnusedFirmwarePorts: ScreenFirmwareTransferPort, ScreenFirmwareDeviceInspector {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer {
        preconditionFailure("Initialization must not flash firmware")
    }
    func sendActivationEnd() async throws { preconditionFailure("Initialization must not activate firmware") }
    func release() {}
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation { preconditionFailure("Unexpected firmware inspection") }
    func queryRunningFirmwareVersion() async throws -> String { preconditionFailure("Unexpected firmware version query") }
}

private struct InitializationEmptyJournal: ScreenFirmwareActivationJournalStore {
    func load() async throws -> ScreenFirmwareActivationRecord? { nil }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { preconditionFailure("Unexpected activation") }
    func resolve(operationID: UUID) async throws -> Bool { preconditionFailure("Unexpected activation") }
}
