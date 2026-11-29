import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApplication
@testable import SlashVibeInfrastructure
import Testing
@testable import SlashVibeDeviceClient

@Suite
struct WirelessHallRemoteSettingsTests {
    @Test(arguments: ["flags", "normalized_mv", "physical_mv", "raw_adc", "supply_mv", "range_mv", "received_ms"])
    func partialV2SnapshotIsRejected(_ missing: String) {
        let line = remoteReply.split(separator: " ").filter { !$0.hasPrefix(missing + "=") }.joined(separator: " ")
        #expect(throws: WirelessHallCalibrationError.invalidResponse) { try DeviceRuntimeIPCWirelessHallCalibrationSession.parse(line, operation: .query) }
    }
    @Test func calibrationPreservesReadbackRangeAndPollsFreshQuery() async throws {
        let session = RemoteHallSession()
        let coordinator = makeRemoteHall(session)
        try await coordinator.calibrate()
        #expect(await session.operations == [.query, .startRange(90), .query])
        #expect(await coordinator.snapshot().phase == .succeeded)
    }
    @Test func writesRequireSavedReadbackAndStaySerialized() async throws {
        let session = RemoteHallSession()
        let coordinator = makeRemoteHall(session)
        for operation in [WirelessHallOperation.setRange(30), .led(true), .stream(true)] { try await coordinator.configure(operation) }
        #expect(await session.operations == [.setRange(30), .led(true), .stream(true)])
        #expect(await coordinator.snapshot().observation?.remote?.streamEnabled == true)
        #expect(await coordinator.snapshot().phase == .settingsSaved)
        await session.rejectNext()
        try await coordinator.configure(.led(false))
        #expect(await coordinator.snapshot().phase == .outcomeUnknown)
        #expect(await coordinator.snapshot().failure == .deviceRejected(.storage))
    }
    @Test(arguments: [false, true])
    func captureRestoresOriginalPersistentSettingAndRecordsLabels(_ original: Bool) async throws {
        let session = RemoteHallSession(stream: original)
        let coordinator = makeRemoteHall(session)
        try await coordinator.startCapture(seconds: 1)
        try await coordinator.markCondition(.detachedClosed)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await coordinator.snapshot().capture?.records.isEmpty != false {
            try #require(ContinuousClock.now < deadline); await Task.yield()
        }
        await #expect(throws: WirelessHallCalibrationError.busy) { try await coordinator.configure(.led(true)) }
        await coordinator.stopCapture()
        let capture = try #require(await coordinator.snapshot().capture)
        #expect(!capture.active && capture.restorationConfirmed && capture.originalStreamEnabled == original)
        #expect(capture.records.first?.condition == .detachedClosed)
        #expect(capture.records.first?.observation.remote?.deviceTimeMS == UInt32.max)
        #expect(await session.stream == original)
        #expect(await session.operations.filter { if case .stream = $0 { true } else { false } } == (original ? [] : [.stream(true), .stream(false)]))
        #expect(await session.releases == 1)
    }
    @Test func captureRestorationFailureIsExplicitAndKeepsRecords() async throws {
        let session = RemoteHallSession(restoreFails: true)
        let coordinator = makeRemoteHall(session)
        try await coordinator.startCapture(seconds: 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await coordinator.snapshot().capture?.records.isEmpty != false {
            try #require(ContinuousClock.now < deadline); await Task.yield()
        }
        await coordinator.stopCapture()
        let snapshot = await coordinator.snapshot()
        #expect(snapshot.phase == .outcomeUnknown && snapshot.capture?.restorationConfirmed == false)
        #expect(snapshot.capture?.records.isEmpty == false)
    }
    @Test func missingCompleteGroupsPublishInterruptedInsteadOfZeroReadings() async throws {
        let session = RemoteHallSession(stream: true, noSamples: true)
        let coordinator = makeRemoteHall(session)
        try await coordinator.startCapture(seconds: 1)
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await coordinator.snapshot().capture?.streamInterrupted != true {
            try #require(ContinuousClock.now < deadline); await Task.yield()
        }
        await coordinator.stopCapture()
        let capture = try #require(await coordinator.snapshot().capture)
        #expect(capture.stale && capture.streamInterrupted && capture.records.isEmpty && capture.restorationConfirmed)
    }
    @Test func temporaryTelemetrySilenceStillAllowsRestoringStream() async throws {
        let cdc = RemoteHallCDC()
        let session = DeviceRuntimeIPCWirelessHallCalibrationSession(cdc: cdc)
        #expect(try await session.request(.sample, timeout: .seconds(1)).result == .noSample)
        let restored = try await session.request(.stream(false), timeout: .seconds(1))
        #expect(restored.remote?.streamEnabled == false)
        await session.release()
        #expect(await cdc.commands == ["SVDBG:HALL SAMPLE", "SVDBG:HALL STREAM 0"])
    }
}
private let remoteReply = "SVDBG:HALL op=QUERY transport=ESP_OK transaction=1 result=0 state=4 calibrated=1 sample_valid=1 position=2 version=2 flags=1884 normalized_mv=1500 baseline_mv=1480 range_mv=90 physical_mv=1480 raw_adc=465 supply_mv=3298 sample_sequence=255 device_time_ms=4294967295 received_ms=42 age_ms=0"
actor RemoteHallSession: WirelessHallCalibrationSession {
    var operations: [WirelessHallOperation] = []
    var stream: Bool
    var led = false
    var range: UInt16 = 90
    var releases = 0
    var reject = false
    let restoreFails: Bool
    let noSamples: Bool
    init(stream: Bool = false, restoreFails: Bool = false, noSamples: Bool = false) {
        self.stream = stream; self.restoreFails = restoreFails; self.noSamples = noSamples
    }
    func rejectNext() { reject = true }
    func request(_ op: WirelessHallOperation, timeout: Duration) throws -> WirelessHallObservation {
        operations.append(op)
        if op == .sample && noSamples { return .init(state: .idle, result: .noSample, calibrated: false, sampleValid: false, position: .unknown) }
        let rejected = reject || (restoreFails && op == .stream(false)); reject = false
        if !rejected {
            switch op {
            case .stream(let value): stream = value
            case .led(let value): led = value
            case .setRange(let value): range = value
            default: break
            }
        }
        let state: WirelessHallObservation.State = op.isStart ? .capturing : .ready
        let flags: UInt16 = UInt16(state.rawValue) | 0x458 | (stream ? 0x200 : 0) | (led ? 0x100 : 0)
        return .init(state: state, result: rejected ? .storage : .ok, calibrated: true, sampleValid: true, position: .closed,
                     remote: .init(flags: flags, normalizedMV: 1500, baselineMV: 1480, rangeMV: range, physicalMV: 1480,
                                   rawADC: 465, supplyMV: 3298, sampleSequence: 255, deviceTimeMS: .max, receivedMS: 42))
    }
    func release() { releases += 1 }
}
private struct RemoteHallStarter: WirelessHallCalibrationSessionStarter {
    let session: RemoteHallSession
    func acquire() -> any WirelessHallCalibrationSession { session }
}
private func makeRemoteHall(_ session: RemoteHallSession) -> WirelessHallCalibrationCoordinator {
    .init(screen: .init(transfer: RemoteHallPorts(), deviceInspector: RemoteHallPorts(), activationJournal: RemoteHallJournal()),
          provider: RemoteHallStarter(session: session), validateActivation: {}, isVoiceBusy: { false }, pollInterval: .milliseconds(1))
}
private struct RemoteHallPorts: ScreenFirmwareTransferPort, ScreenFirmwareDeviceInspector {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer { preconditionFailure("No firmware transfer") }
    func sendActivationEnd() async throws { preconditionFailure("No activation") }
    func release() {}
    func queryRunningFirmwareVersion() async throws -> String { preconditionFailure("No firmware version query") }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation { preconditionFailure("No hardware inspection") }
}
private struct RemoteHallJournal: ScreenFirmwareActivationJournalStore {
    func load() async throws -> ScreenFirmwareActivationRecord? { nil }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { preconditionFailure("No activation") }
    func resolve(operationID: UUID) async throws -> Bool { preconditionFailure("No activation") }
}

actor RemoteHallCDC: FirmwareMaintenanceSession {
    nonisolated let events: AsyncStream<FirmwareMaintenanceSessionEvent>
    let continuation: AsyncStream<FirmwareMaintenanceSessionEvent>.Continuation
    var commands: [String] = []
    init() {
        let stream = AsyncStream<FirmwareMaintenanceSessionEvent>.makeStream()
        events = stream.stream; continuation = stream.continuation
    }
    func send(_ request: USBMaintenanceRequest) {
        Issue.record("Hall settings must not send maintenance requests")
    }
    func send(debugCommand command: String) {
        commands.append(command)
        if command.contains("SAMPLE") { continuation.yield(.line("SVDBG:HALL op=SAMPLE transport=ESP_ERR_TIMEOUT")) }
        else { continuation.yield(.line(remoteReply.replacingOccurrences(of: "op=QUERY", with: "op=STREAM").replacingOccurrences(of: "flags=1884", with: "flags=1372"))) }
    }
    func release() { continuation.finish() }
}
