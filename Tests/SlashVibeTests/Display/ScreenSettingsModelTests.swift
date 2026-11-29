import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

@Suite
@MainActor
struct ScreenSettingsModelTests {
    @Test
    func rapidDraftUpdatesReachCoordinatorInOrder() async throws {
        let transport = ScreenSettingsModelTransport()
        let coordinator = ScreenSettingsCoordinator(transport: transport)
        await coordinator.start()
        transport.emitConnection(ScreenConnectionState(
            phase: .ready,
            deviceInfo: ScreenDeviceInfo(
                deviceID: "P4",
                firmwareVersion: "test",
                supportsConfigSyncV2: true
            )
        ))
        let get = try await transport.waitForCommand(count: 1)
        let initial = ScreenSettingsValues(
            joystickOrientation: .normal,
            brightnessPercent: 60,
            soundEffectsEnabled: true,
            startupSoundEnabled: true,
            startupPreset: .ps5
        )
        transport.emitResponse(ScreenSettingsResponse(
            kind: .snapshot,
            status: .ok,
            requestID: get.requestID,
            authoritativeSnapshot: ScreenSettingsSnapshot(revision: 1, values: initial),
            fieldMask: .known,
            detail: 0
        ))
        try await waitForScreenSettingsCoordinator(coordinator) { $0.phase == .loaded }

        let model = ScreenSettingsModel(coordinator: coordinator)
        let observation = Task { await model.start() }
        let activationGet = try await transport.waitForCommand(count: 2)
        #expect(activationGet.kind == .getSnapshot)
        transport.emitResponse(ScreenSettingsResponse(
            kind: .snapshot,
            status: .ok,
            requestID: activationGet.requestID,
            authoritativeSnapshot: ScreenSettingsSnapshot(revision: 1, values: initial),
            fieldMask: .known,
            detail: 0
        ))
        try await waitForScreenSettingsModel(model) { $0.phase == .loaded }
        for brightness in 61...100 {
            model.update { $0.brightnessPercent = UInt8(brightness) }
        }
        await model.waitForPendingOperations()

        #expect(await coordinator.snapshot().draft?.brightnessPercent == 100)
        observation.cancel()
    }
}

private enum ScreenSettingsModelTestError: Error { case timeout }

private func waitForScreenSettingsCoordinator(
    _ coordinator: ScreenSettingsCoordinator,
    where predicate: @escaping @Sendable (ScreenSettingsSyncSnapshot) -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(1)
    while clock.now < deadline {
        if predicate(await coordinator.snapshot()) { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw ScreenSettingsModelTestError.timeout
}

@MainActor
private func waitForScreenSettingsModel(
    _ model: ScreenSettingsModel,
    where predicate: (ScreenSettingsSyncSnapshot) -> Bool
) async throws {
    let clock = ContinuousClock()
    let deadline = clock.now + .seconds(1)
    while clock.now < deadline {
        if predicate(model.snapshot) { return }
        try await Task.sleep(for: .milliseconds(10))
    }
    throw ScreenSettingsModelTestError.timeout
}

private final class ScreenSettingsModelTransport: ScreenSettingsTransport, @unchecked Sendable {
    let settingsResponses: AsyncStream<ScreenSettingsResponse>
    let connectionStates: AsyncStream<ScreenConnectionState>
    private let responseContinuation: AsyncStream<ScreenSettingsResponse>.Continuation
    private let connectionContinuation: AsyncStream<ScreenConnectionState>.Continuation
    private let lock = NSLock()
    private var storedCommands: [ScreenSettingsCommand] = []

    init() {
        (settingsResponses, responseContinuation) = AsyncStream.makeStream()
        (connectionStates, connectionContinuation) = AsyncStream.makeStream()
    }

    func sendSettingsCommand(_ command: ScreenSettingsCommand) async throws {
        lock.withLock { storedCommands.append(command) }
    }

    func emitConnection(_ state: ScreenConnectionState) {
        connectionContinuation.yield(state)
    }

    func emitResponse(_ response: ScreenSettingsResponse) {
        responseContinuation.yield(response)
    }

    func waitForCommand(count: Int) async throws -> ScreenSettingsCommand {
        let clock = ContinuousClock()
        let deadline = clock.now + .seconds(1)
        while clock.now < deadline {
            if let command = lock.withLock({
                storedCommands.count >= count ? storedCommands[count - 1] : nil
            }) {
                return command
            }
            try await Task.sleep(for: .milliseconds(10))
        }
        throw ScreenSettingsModelTestError.timeout
    }
}
