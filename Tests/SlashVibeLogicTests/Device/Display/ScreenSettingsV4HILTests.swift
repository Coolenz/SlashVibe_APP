import SlashVibeDeviceProtocols
import Foundation
import Testing
@testable import SlashVibeApplication
@testable import SlashVibeDomain
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceRuntimeCore

@Suite(.serialized)
struct ScreenSettingsV4HILTests {
    @Test(.enabled(
        if: ProcessInfo.processInfo.environment["SLASHVIBE_V4_CONFIG_HIL_PORT"] != nil
            && ProcessInfo.processInfo.environment["SLASHVIBE_V4_CONFIG_HIL_VERSION"] != nil,
        "Requires an explicit V4 CDC port and firmware version, to keep regular tests from taking over the product serial port."
    ))
    func productTransportPersistsAndReconcilesAuthoritativeSettings() async throws {
        let port = try #require(ProcessInfo.processInfo.environment["SLASHVIBE_V4_CONFIG_HIL_PORT"])
        let expectedVersion = try #require(
            ProcessInfo.processInfo.environment["SLASHVIBE_V4_CONFIG_HIL_VERSION"]
        )
        try #require(!port.isEmpty)
        try #require(!expectedVersion.isEmpty)

        let transport = CDCTransport(serialPath: port)
        let coordinator = ScreenSettingsCoordinator(
            transport: CDCSettingsTransport(transport: transport)
        )
        await coordinator.start()
        await transport.start()
        var original: ScreenSettingsSnapshot?

        do {
            let baseline = try await waitForSnapshot(coordinator) {
                $0.phase == .loaded && $0.authoritative != nil
            }
            let originalSnapshot = try #require(baseline.authoritative)
            original = originalSnapshot
            let device = try await transport.inspectCurrentDevice()
            try validate(device, expectedVersion: expectedVersion)

            var draft = originalSnapshot.values
            draft.joystickOrientation = nextOrientation(after: draft.joystickOrientation)
            draft.brightnessPercent = draft.brightnessPercent == 60 ? 70 : 60
            let candidate = draft

            await coordinator.updateDraft(candidate)
            await coordinator.save()
            let saved = try await waitForSnapshot(coordinator) {
                $0.phase == .loaded && $0.authoritative?.values == candidate
            }
            let savedRevision = try #require(saved.authoritative?.revision)
            #expect(savedRevision == originalSnapshot.revision &+ 1)

            await transport.stop()
            _ = try await waitForSnapshot(coordinator) {
                $0.phase == .reconnecting || $0.phase == .outcomeUnknown
            }
            await transport.start()
            let reconnected = try await waitForSnapshot(coordinator) {
                $0.phase == .loaded && $0.authoritative?.values == candidate
            }
            #expect(reconnected.authoritative?.revision == savedRevision)

            let restored = try await restore(original: originalSnapshot, using: coordinator)
            #expect(restored.authoritative?.revision == savedRevision &+ 1)
        } catch {
            let primaryError = error
            var cleanupError: Error?
            if let original {
                do {
                    await transport.start()
                    _ = try await restore(original: original, using: coordinator)
                } catch {
                    cleanupError = error
                }
            }
            await transport.stop()
            await coordinator.stop()
            if let cleanupError {
                throw V4HILCleanupFailure(primary: primaryError, cleanup: cleanupError)
            }
            throw primaryError
        }

        await transport.stop()
        await coordinator.stop()
    }

    private func validate(
        _ device: ScreenFirmwareDeviceObservation,
        expectedVersion: String
    ) throws {
        guard device.applicationName == "lvgl_demo_v9" else {
            throw V4HILQualificationError.unexpectedApplication(
                expected: "lvgl_demo_v9",
                actual: device.applicationName
            )
        }
        guard device.version == expectedVersion else {
            throw V4HILQualificationError.unexpectedVersion(
                expected: expectedVersion,
                actual: device.version ?? "<not reported>"
            )
        }
        guard device.runningPartition == device.configuredPartition else {
            throw V4HILQualificationError.partitionMismatch(
                running: device.runningPartition,
                configured: device.configuredPartition
            )
        }
        guard device.health?.state == "valid", device.health?.pendingVerify == false else {
            throw V4HILQualificationError.unhealthy(device.health)
        }
    }

    private func nextOrientation(
        after current: ScreenJoystickOrientation
    ) -> ScreenJoystickOrientation {
        let orientations = ScreenJoystickOrientation.allCases
        guard let currentIndex = orientations.firstIndex(of: current) else { return .normal }
        return orientations[(currentIndex + 1) % orientations.count]
    }

    private func restore(
        original: ScreenSettingsSnapshot,
        using coordinator: ScreenSettingsCoordinator
    ) async throws -> ScreenSettingsSyncSnapshot {
        var loaded = try await waitForSnapshot(coordinator) {
            $0.phase == .loaded && $0.authoritative != nil
        }
        if loaded.authoritative?.values == original.values { return loaded }
        await coordinator.updateDraft(original.values)
        await coordinator.save()
        loaded = try await waitForSnapshot(coordinator) {
            $0.phase == .loaded && $0.authoritative?.values == original.values
        }
        return loaded
    }

    private func waitForSnapshot(
        _ coordinator: ScreenSettingsCoordinator,
        timeout: TimeInterval = 8,
        sourceLocation: SourceLocation = #_sourceLocation,
        matching predicate: @escaping @Sendable (ScreenSettingsSyncSnapshot) -> Bool
    ) async throws -> ScreenSettingsSyncSnapshot {
        guard await eventuallyHolds(
            timeout: .seconds(timeout),
            sourceLocation: sourceLocation,
            { predicate(await coordinator.snapshot()) }
        ) else {
            throw V4HILError.timeout(await coordinator.snapshot())
        }
        return await coordinator.snapshot()
    }
}

private enum V4HILError: Error {
    case timeout(ScreenSettingsSyncSnapshot)
}

private enum V4HILQualificationError: Error, Equatable {
    case unexpectedApplication(expected: String, actual: String?)
    case unexpectedVersion(expected: String, actual: String)
    case partitionMismatch(running: String, configured: String)
    case unhealthy(ScreenFirmwareDeviceHealth?)
}

private struct V4HILCleanupFailure: Error, CustomStringConvertible {
    let primary: any Error
    let cleanup: any Error

    var description: String {
        "V4 CONFIG HIL failed: \(primary); restoring the original settings also failed: \(cleanup)"
    }
}
