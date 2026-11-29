import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

@Suite
@MainActor
struct DeviceInitializationModelTests {
    /// Opening the settings page only observes and does not probe hardware; a check only enables the install button, and pressing install is what really starts it.
    @Test func settingsPageTouchesNoHardwareAndOnlyExplicitCheckEnablesStart() async throws {
        let coordinator = InitializationModelDouble()
        let model = DeviceInitializationModel(coordinator: coordinator)
        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        try await hydrate(model)
        #expect(await coordinator.checks == 0)
        #expect(await coordinator.starts == 0)
        #expect(!model.uiState.canStart)
        // Pressing install while unchecked does not start the hardware.
        await model.execute(checkOnly: false)
        #expect(await coordinator.starts == 0)
        await model.execute(checkOnly: true)
        #expect(model.uiState.canStart)
        #expect(await coordinator.starts == 0)
        await model.execute(checkOnly: false)
        #expect(await coordinator.starts == 1)
        #expect(model.uiState.snapshot.phase == .succeeded)
    }

    @Test(arguments: ["-1", "3291", "1.5", "30mV", "+30", "1e2"])
    func invalidRangeDisablesStartAndSendsNothing(_ input: String) async throws {
        let coordinator = InitializationModelDouble()
        let model = DeviceInitializationModel(coordinator: coordinator)
        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        try await hydrate(model)
        await model.execute(checkOnly: true)
        model.setHallRangeInput(input)
        #expect(model.uiState.hallRangeError == .invalidHallRange)
        #expect(!model.uiState.canStart)
        await model.execute(checkOnly: false)
        #expect(await coordinator.starts == 0)
    }

    @Test(arguments: ["", "0", "30", "3290"])
    func validRangeReachesCoordinator(_ input: String) async throws {
        let coordinator = InitializationModelDouble()
        let model = DeviceInitializationModel(coordinator: coordinator)
        let observation = Task { await model.observe() }
        defer { observation.cancel() }
        try await hydrate(model)
        await model.execute(checkOnly: true)
        model.setHallRangeInput(input)
        await model.execute(checkOnly: false)
        #expect(await coordinator.requestedRange == (try DeviceHallRange(input: input)))
        #expect(await coordinator.starts == 1)
    }

    @Test func customInputOnOldFirmwareExplainsWhyStartIsDisabled() {
        var state = DeviceInitializationUIState()
        state.isHydrated = true
        state.snapshot.capabilities = .init(txRevision: 0x01010071, supportsCombinedInitialization: true)
        state.hallRangeInput = "30"
        #expect(state.hallRangeError == .unsupportedHallRange)
        #expect(!state.canStart)
        state.hallRangeInput = "0"
        #expect(state.canStart)
    }

    @Test func closingObservationDoesNotCancelAnAcceptedOperation() async throws {
        let coordinator = InitializationModelDouble(delay: true)
        let model = DeviceInitializationModel(coordinator: coordinator)
        let observation = Task { await model.observe() }
        try await hydrate(model)
        await model.execute(checkOnly: true)
        let action = Task { await model.execute(checkOnly: false) }
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while await coordinator.starts == 0 {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
        observation.cancel()
        await action.value
        #expect(await coordinator.snapshot().phase == .succeeded)
        #expect(!model.uiState.isWorking)
    }

    private func hydrate(_ model: DeviceInitializationModel) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !model.uiState.isHydrated {
            try #require(ContinuousClock.now < deadline)
            await Task.yield()
        }
    }
}

actor InitializationModelDouble: DeviceInitializationCoordination {
    private var value = DeviceInitializationSnapshot()
    private var continuation: AsyncStream<DeviceInitializationSnapshot>.Continuation?
    let delay: Bool
    var checks = 0
    var starts = 0
    var requestedRange: DeviceHallRange?
    init(delay: Bool = false) { self.delay = delay }
    func makeSnapshotStream() -> AsyncStream<DeviceInitializationSnapshot> {
        AsyncStream { continuation in
            self.continuation = continuation; continuation.yield(value)
        }
    }
    func snapshot() -> DeviceInitializationSnapshot { value }
    func checkDevice() {
        checks += 1
        value.capabilities = .init(txRevision: 0x01010072, supportsCombinedInitialization: true, supportsCustomHallRange: true)
        continuation?.yield(value)
    }
    func initialize(hallRange: DeviceHallRange) async throws {
        requestedRange = hallRange
        starts += 1; value.phase = .running
        continuation?.yield(value)
        if delay { try await Task.sleep(for: .milliseconds(30)) }
        value.phase = .succeeded; continuation?.yield(value)
    }
}
