import Foundation
import SlashVibeDeviceProtocols
import SlashVibeApplication
import SlashVibeDomain
import Testing

@Suite
struct UpdateActivityRegistryTests {
    @Test
    func exclusiveAcrossKinds() async throws {
        let registry = UpdateActivityRegistry(isVoiceBusy: { false })
        try await registry.begin(.softwareUpdate)
        do {
            try await registry.begin(.deviceFirmware)
            Issue.record("expected busy conflict")
        } catch let error as UpdateActivityConflictError {
            #expect(error == .busy(with: .softwareUpdate))
        }
        await registry.end(.softwareUpdate)
        try await registry.begin(.deviceFirmware)
        #expect(await registry.activeKinds() == [.deviceFirmware])
    }

    @Test(.bug(id: "overlapping-device-updates-share-one-lock"))
    func anotherFirmwareOperationCannotTakeAnActiveInstallLock() async throws {
        let registry = UpdateActivityRegistry(isVoiceBusy: { false })
        try await registry.begin(.deviceFirmware)

        await #expect(throws: UpdateActivityConflictError.busy(with: .deviceFirmware)) {
            try await registry.begin(.deviceFirmware)
        }
        #expect(await registry.activeKinds() == [.deviceFirmware])

        await registry.end(.deviceFirmware)
        try await registry.begin(.deviceFirmware)
        #expect(await registry.activeKinds() == [.deviceFirmware])
        await registry.end(.deviceFirmware)
        #expect(await registry.activeKinds().isEmpty)
    }
}
