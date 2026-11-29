import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
@testable import SlashVibeApp
import Testing

@Suite
@MainActor
struct WirelessHallCalibrationModelTests {
    @Test func openingPageOnlyObservesAndExplicitStartUsesWirelessCoordinator() async throws {
        let coordinator = HallModelDouble()
        let model = WirelessHallCalibrationModel(coordinator: coordinator)
        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !model.uiState.isHydrated { try #require(ContinuousClock.now < deadline); await Task.yield() }
        #expect(await coordinator.operations.isEmpty)
        #expect(model.uiState.canStart)
        await model.execute(.start)
        #expect(await coordinator.operations == [.start])
        #expect(model.uiState.snapshot.phase == .succeeded)
    }
    @Test func settingsUseTheSameCoordinatorAndCaptureDisablesLegacyCancel() async throws {
        let coordinator = HallModelDouble()
        let model = WirelessHallCalibrationModel(coordinator: coordinator)
        await model.observe()
        for operation in [WirelessHallOperation.setRange(30), .led(true), .stream(false), .startRange(90)] {
            await model.execute(operation)
        }
        #expect(await coordinator.operations == [.setRange(30), .led(true), .stream(false), .startRange(90)])
        var state = WirelessHallCalibrationUIState()
        state.isHydrated = true; state.snapshot.phase = .running; state.snapshot.capture = .init()
        state.snapshot.capture?.active = true
        #expect(!state.canCancel && !state.canStart)
    }
    @Test func uncertainOutcomeAllowsQueryAndCancel() {
        var state = WirelessHallCalibrationUIState()
        state.isHydrated = true; state.snapshot.phase = .outcomeUnknown
        #expect(state.canStart)
        #expect(state.canCancel)
        state.snapshot.phase = .cancelling
        #expect(!state.canStart)
        #expect(!state.canCancel)
    }
}
actor HallModelDouble: WirelessHallCalibrationCoordination {
    var operations: [WirelessHallOperation] = []
    var value = WirelessHallCalibrationSnapshot()
    func makeSnapshotStream() -> AsyncStream<WirelessHallCalibrationSnapshot> { AsyncStream { $0.yield(value); $0.finish() } }
    func snapshot() -> WirelessHallCalibrationSnapshot { value }
    func calibrate() { operations.append(.start); value.phase = .succeeded }
    func query() { operations.append(.query) }
    func cancel() { operations.append(.cancel); value.phase = .cancelled }
    func configure(_ operation: WirelessHallOperation) { operations.append(operation); value.phase = .succeeded }
    func startCapture(seconds: Int) { value.capture = .init(); value.capture?.active = true }
    func stopCapture() { value.capture?.active = false }
    func markCondition(_ condition: WirelessHallCondition) { value.capture?.condition = condition }
}
