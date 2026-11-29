import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

// MARK: - Two stubs (shape aligned with the existing stubs of DeviceFirmwareRemoteUpdateFlowTests)

private struct PreflightScreenDouble: ScreenFirmwareTransferPort, ScreenFirmwareDeviceInspector, ScreenFirmwareActivationJournalStore {
    func prepare(image: ScreenFirmwareImageArtifact, progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer {
        throw DeviceFirmwareUpdateError.invalidRequest("unused")
    }
    func sendActivationEnd() async throws {}
    func release() async {}
    func queryRunningFirmwareVersion() async throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation {
        throw ScreenFirmwareDeviceInspectionError.deviceNotReady
    }
    func load() async throws -> ScreenFirmwareActivationRecord? { nil }
    func reserve(_ record: ScreenFirmwareActivationRecord) async throws -> ScreenFirmwareActivationReservation { .reserved }
    func resolve(operationID: UUID) async throws -> Bool { true }
}

private struct StubScreenImageInspector: ScreenFirmwareImageInspector {
    func inspectImage(at url: URL) throws -> ScreenFirmwareImageArtifact {
        ScreenFirmwareImageArtifact(
            metadata: .init(url: url, displayName: url.lastPathComponent, projectName: "lvgl_demo_v9",
                            version: "0.3.60", buildDate: "Oct 12 2026 10:00:00",
                            byteCount: 300, sha256: "img-sha",
                            elfSHA256: String(repeating: "b", count: 64)),
            contents: Data(repeating: 1, count: 300))
    }
}

private struct StubAssetsInspector: ScreenUIAssetInspector {
    func inspectAssets(at url: URL) throws -> ScreenUIAssetArtifact {
        ScreenUIAssetArtifact(
            metadata: .init(byteCount: 200, sha256: "assets-sha", schema: 1, packVersion: "1.1.0"),
            contents: Data(repeating: 2, count: 200))
    }
}

private struct StubMicInspector: MicFirmwareImageInspector {
    func inspect(target: DeviceFirmwareTarget, imageURL: URL, manifestURL: URL?) throws -> MicFirmwareArtifact {
        MicFirmwareArtifact(
            metadata: .init(target: target, productID: "AC710RX", version: "1.0.0.38",
                            revision: 16777254, byteCount: 1, sha256: "s"),
            contents: Data())
    }
}

private struct StubMicSessionStarter: MicFirmwareSessionStarter {
    func acquire(target: DeviceFirmwareTarget) async throws -> any MicFirmwareSession {
        throw DeviceFirmwareUpdateError.invalidRequest("unused")
    }
}

private struct StubMicJournal: MicFirmwareActivationJournalStore {
    func load() async throws -> MicFirmwareActivationRecord? { nil }
    func reserve(_ record: MicFirmwareActivationRecord) async throws {}
    func resolve(operationID: UUID) async throws {}
}

private struct StubControllerUSB: ControllerUSBSource {
    func checkControllerUSB() async throws -> ControllerUSBObservation {
        .init(connected: true, protocolReady: true)
    }
}

// MARK: - Suite

@Suite
struct DeviceFirmwareUpdateCoordinatorPreflightTests {
    private func makeCoordinator() -> DeviceFirmwareUpdateCoordinator {
        let screen = ScreenFirmwareUpdateCoordinator(
            transfer: PreflightScreenDouble(), deviceInspector: PreflightScreenDouble(),
            activationJournal: PreflightScreenDouble())
        return DeviceFirmwareUpdateCoordinator(
            screen: screen,
            controller: StubControllerUSB(),
            screenInspector: StubScreenImageInspector(),
            assetsInspector: StubAssetsInspector(),
            micInspector: StubMicInspector(),
            provider: StubMicSessionStarter(),
            journal: StubMicJournal())
    }

    /// P4 preflight metadata must carry the assets byte count: unified progress denominator = image + assets,
    /// If the pass-through breaks, the denominator silently shrinks (the progress bar reaches 100% early); with no assets the field stays nil.
    @Test
    func preflightP4CarriesAssetsByteCountOnlyWhenAssetsExist() async throws {
        let coordinator = makeCoordinator()
        let imageURL = URL(fileURLWithPath: "/tmp/sv-p4/image.bin")
        let withAssets = try await coordinator.preflight(
            target: .p4,
            imageURL: imageURL,
            assetsURL: URL(fileURLWithPath: "/tmp/sv-p4/assets.bin"))
        #expect(withAssets.byteCount == 300)
        #expect(withAssets.assetsByteCount == 200)

        let withoutAssets = try await coordinator.preflight(target: .p4, imageURL: imageURL)
        #expect(withoutAssets.byteCount == 300)
        #expect(withoutAssets.assetsByteCount == nil)
    }
}
