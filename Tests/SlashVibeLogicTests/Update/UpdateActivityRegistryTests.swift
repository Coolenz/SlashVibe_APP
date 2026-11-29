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

}
