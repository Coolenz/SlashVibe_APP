import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication
import Testing

@Suite
struct WirelessHallCalibrationCoordinatorTests {
    @Test func pendingScreenActivationDoesNotBlockHallOrClearUpgradeEvidence() async throws {
        let record = ScreenFirmwareActivationRecord(operationID: UUID(), imageSHA256: String(repeating: "ab", count: 32),
            imageProjectName: "lvgl_demo_v9", imageVersion: "0.3.68", imageByteCount: 700,
            targetPartition: "ota_1", createdAt: Date())
        let journal = HallEmptyJournal(pending: record)
        let screen = ScreenFirmwareUpdateCoordinator(transfer: HallUnusedPorts(), deviceInspector: HallUnusedPorts(), activationJournal: journal)
        let session = HallSessionDouble()
        let coordinator = WirelessHallCalibrationCoordinator(screen: screen, provider: HallStarter(session: session),
            validateActivation: {}, isVoiceBusy: { false }, pollInterval: .milliseconds(1))
        try await coordinator.calibrate()
        #expect(await coordinator.snapshot().phase == .succeeded)
        #expect(try await journal.load() == record)
        await #expect(throws: ScreenFirmwareUpdateError.self) {
            try await screen.withPeripheralMaintenance { true }
        }
        try await screen.withPeripheralMaintenance(requiresResolvedActivation: false) {
            try await coordinator.query()
        }
        #expect(await coordinator.snapshot().failure == .busy)
        #expect(await session.operations == [.query, .start, .query])
    }

    @Test func startPollsUntilSavedWithoutPairingOrUSBInspection() async throws {
        let session = HallSessionDouble()
        let coordinator = make(session)
        try await coordinator.calibrate()
        #expect(await coordinator.snapshot().phase == .succeeded)
        #expect(await session.operations == [.query, .start, .query])
        #expect(await session.releases == 1)

        // Already ready in the old session does not count as a new calibration: a standalone query stays idle and sends one query.
        let querySession = HallSessionDouble()
        let queryCoordinator = make(querySession)
        try await queryCoordinator.query()
        #expect(await queryCoordinator.snapshot().phase == .idle)
        #expect(await querySession.operations == [.query])
    }
    @Test func deadlineReleasesAndNeverRestarts() async throws {
        let session = HallSessionDouble(alwaysActive: true)
        let coordinator = make(session, timeout: .milliseconds(15))
        try await coordinator.calibrate()
        #expect(await coordinator.snapshot().phase == .outcomeUnknown)
        #expect(await coordinator.snapshot().failure == .timeout)
        #expect(await session.operations.filter { $0 == .start }.count == 1)
        #expect(await session.releases == 1)
    }
    @Test(arguments: [false, true])
    func cancellationIsSerializedAndStorageBusyNeverClaimsCancelled(_ storageBusy: Bool) async throws {
        let session = HallSessionDouble(alwaysActive: true, cancelBusy: storageBusy)
        let coordinator = make(session)
        let task = Task { try await coordinator.calibrate() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !(await session.operations.contains(.start)) {
            try #require(ContinuousClock.now < deadline); await Task.yield()
        }
        try await coordinator.cancel()
        try await task.value
        #expect(await coordinator.snapshot().phase == (storageBusy ? .outcomeUnknown : .cancelled))
        #expect(await session.operations.filter { $0 == .cancel }.count == 1)
        #expect(await session.releases == 1)
    }
    @Test(arguments: [WirelessHallObservation.Result.storage, .noSample, .timeout])
    func failedDeviceReplyIsNotSuccess(_ result: WirelessHallObservation.Result) async throws {
        let session = HallSessionDouble(startResult: result)
        let coordinator = make(session)
        try await coordinator.calibrate()
        #expect(await coordinator.snapshot().failure == .deviceRejected(result))
        #expect(await coordinator.snapshot().phase != .succeeded)
    }
    @Test func readyWithoutSavedFlagIsRejected() async throws {
        let session = HallSessionDouble(saved: false)
        let coordinator = make(session)
        try await coordinator.calibrate()
        #expect(await coordinator.snapshot().failure == .invalidResponse)
    }
    @Test func recordingBlocksBeforeSessionAcquisition() async throws {
        let session = HallSessionDouble()
        let coordinator = make(session, voiceBusy: true)
        try await coordinator.calibrate()
        #expect(await coordinator.snapshot().failure == .busy)
        #expect(await session.operations.isEmpty)
        #expect(await session.releases == 0)
    }
    private func make(_ session: HallSessionDouble, timeout: Duration = .seconds(1), voiceBusy: Bool = false) -> WirelessHallCalibrationCoordinator {
        let screen = ScreenFirmwareUpdateCoordinator(transfer: HallUnusedPorts(), deviceInspector: HallUnusedPorts(), activationJournal: HallEmptyJournal())
        return .init(screen: screen, provider: HallStarter(session: session), validateActivation: {},
                     isVoiceBusy: { voiceBusy }, timeout: timeout, pollInterval: .milliseconds(1))
    }
}
struct HallStarter: WirelessHallCalibrationSessionStarter {
    let session: HallSessionDouble
    func acquire() -> any WirelessHallCalibrationSession { session }
}
actor HallSessionDouble: WirelessHallCalibrationSession {
    let alwaysActive: Bool
    let cancelBusy: Bool
    let startResult: WirelessHallObservation.Result
    let saved: Bool
    var operations: [WirelessHallOperation] = []
    var releases = 0
    init(alwaysActive: Bool = false, cancelBusy: Bool = false, startResult: WirelessHallObservation.Result = .ok, saved: Bool = true) {
        self.alwaysActive = alwaysActive; self.cancelBusy = cancelBusy; self.startResult = startResult; self.saved = saved
    }
    func request(_ operation: WirelessHallOperation, timeout: Duration) async throws -> WirelessHallObservation {
        operations.append(operation)
        if operation == .cancel { return .init(state: cancelBusy ? .saving : .idle, result: cancelBusy ? .busy : .cancelled, calibrated: false, sampleValid: true, position: .closed) }
        let active = operation == .start || (alwaysActive && operations.count > 1)
        return .init(state: active ? .capturing : .ready, result: operation == .start ? startResult : .ok,
                     calibrated: saved, sampleValid: true, position: .closed)
    }
    func release() { releases += 1 }
}
struct HallUnusedPorts: ScreenFirmwareTransferPort, ScreenFirmwareDeviceInspector {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer { preconditionFailure("No firmware transfer") }
    func sendActivationEnd() async throws { preconditionFailure("No activation") }
    func release() {}
    func queryRunningFirmwareVersion() async throws -> String { preconditionFailure("No firmware version query") }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation { preconditionFailure("No hardware inspection") }
}
struct HallEmptyJournal: ScreenFirmwareActivationJournalStore {
    var pending: ScreenFirmwareActivationRecord? = nil
    func load() async throws -> ScreenFirmwareActivationRecord? { pending }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { preconditionFailure("No activation") }
    func resolve(operationID: UUID) async throws -> Bool { preconditionFailure("No activation") }
}
