import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import SlashVibeInfrastructure
import Testing

@Suite
struct ScreenFirmwareBundleAbortTests {
    @Test
    func manualRecoveryCannotClearRecordsDuringActiveMaintenance() async throws {
        let fixture = AbortFixture()
        defer { fixture.remove() }
        _ = try await fixture.journal.reserve(fixture.record)
        try await fixture.coordinator.withPeripheralMaintenance(requiresResolvedActivation: false) {
            await #expect(throws: ScreenFirmwareUpdateError.installationAlreadyInProgress) {
                try await fixture.coordinator.resetFailedUpdate()
            }
        }
        #expect(try await fixture.journal.load() == fixture.record)
    }

    @Test
    func refreshRecoversCompleteAbortEvidenceAndAllowsAnotherInstall() async throws {
        let fixture = AbortFixture()
        defer { fixture.remove() }
        _ = try await fixture.journal.reserve(fixture.record)
        _ = await fixture.coordinator.refreshActivationStatus()

        #expect(try await fixture.journal.load() == nil)
        let snapshot = await fixture.coordinator.snapshot()
        #expect(snapshot.phase == .failed)
        #expect(snapshot.failure?.requiresReconciliation == false)
        #expect(snapshot.failure?.description.contains("aborted") == true)
        #expect(snapshot.allowsImageSelection)
        #expect(await fixture.transfer.calls == 0)

        // A target slot that was never activated (phase none) is likewise released by abort, without any transfer.
        let empty = AbortFixture(emptyTarget: true)
        defer { empty.remove() }
        _ = try await empty.journal.reserve(empty.record)
        let emptySnapshot = await empty.coordinator.refreshActivationStatus()
        #expect(try await empty.journal.load() == nil)
        #expect(emptySnapshot.phase == .failed)
        #expect(emptySnapshot.failure?.requiresReconciliation == false)
        #expect(emptySnapshot.allowsImageSelection)
        #expect(await empty.transfer.calls == 0)
    }

    @Test(arguments: ["elf", "project", "configured", "running", "pending", "busy",
                      "missing_health", "stale_binding", "attempted"])
    func emptyTargetAloneCannotClearAnUncertainActivation(_ fault: String) async throws {
        let fixture = AbortFixture(fault: fault, emptyTarget: true)
        defer { fixture.remove() }
        _ = try await fixture.journal.reserve(fixture.record)
        let snapshot = await fixture.coordinator.refreshActivationStatus()
        #expect(try await fixture.journal.load() == fixture.record)
        #expect(snapshot.failure?.requiresReconciliation == true)
        #expect(await fixture.transfer.calls == 0)
    }

    /// Only complete abort evidence releases the record: phases that did not reach abort, missing fields, identity/health/binding mismatch,
    /// and an activation already attempted must all keep the record and block image selection.
    @Test
    func incompleteIdentityOrNonAbortedStageCannotResolveTheJournal() async throws {
        let phases = ["none", "corrupt", "staging", "assets_verified", "app_prepared", "missing", "attempted"]
        let defects = [
            "bundle", "app_sha", "asset_sha", "asset_size", "slot", "project", "elf",
            "missing_bundle", "missing_app_sha", "missing_asset_sha", "missing_project", "missing_elf",
            "running", "configured", "health", "pending", "busy", "missing_health", "stale_binding",
        ]
        for fault in phases + defects {
            let fixture = AbortFixture(fault: fault)
            defer { fixture.remove() }
            _ = try await fixture.journal.reserve(fixture.record)
            await #expect(throws: (any Error).self) { try await fixture.coordinator.reconcileCurrentDevice() }
            #expect(try await fixture.journal.load() == fixture.record)
            let snapshot = await fixture.coordinator.snapshot()
            #expect(snapshot.failure?.requiresReconciliation == true)
            #expect(!snapshot.allowsImageSelection)
            #expect(await fixture.transfer.calls == 0)
        }
    }

    /// A pure App record has no bundle transaction; when the device is still running in the original slot the conclusion is "not in effect" and it can be retried.
    @Test
    func appOnlyJournalResolvesAsNotApplied() async throws {
        let fixture = AbortFixture(fault: "app_only")
        defer { fixture.remove() }
        _ = try await fixture.journal.reserve(fixture.record)
        await #expect(throws: (any Error).self) { try await fixture.coordinator.reconcileCurrentDevice() }
        #expect(try await fixture.journal.load() == nil)
        #expect(await fixture.coordinator.snapshot().allowsImageSelection)
        #expect(await fixture.transfer.calls == 0)
    }
}

struct AbortFixture {
    let directory: URL
    let journal: ScreenFirmwareActivationJournal
    let record: ScreenFirmwareActivationRecord
    let transfer: AbortTransfer
    let coordinator: ScreenFirmwareUpdateCoordinator

    init(fault: String = "", emptyTarget: Bool = false) {
        directory = FileManager.default.temporaryDirectory.appendingPathComponent("sv-abort-\(UUID())")
        journal = ScreenFirmwareActivationJournal(fileURL: directory.appendingPathComponent("activation.json"))
        let bundle = ScreenFirmwareBundleActivation(bundleID: String(repeating: "11", count: 32),
            resources: .init(byteCount: 512, sha256: String(repeating: "22", count: 32), schema: 1, packVersion: "1.1.0"),
            targetAssetsPartition: "ui_assets_1", originalRunningPartition: "ota_0", originalConfiguredPartition: "ota_0",
            originalELFSHA256: String(repeating: "33", count: 32), appELFSHA256: String(repeating: "44", count: 32),
            activationEndAttempted: fault == "attempted")
        record = ScreenFirmwareActivationRecord(operationID: UUID(), imageSHA256: String(repeating: "55", count: 32),
            imageProjectName: "lvgl_demo_v9", imageVersion: "0.3.54", imageByteCount: 700,
            targetPartition: "ota_1", createdAt: Date(), bundle: fault == "app_only" ? nil : bundle)

        func hash(_ name: String, _ value: String) -> String? {
            if fault == "missing_" + name { return nil }
            return fault == name ? String(repeating: "ff", count: 32) : value
        }
        let phases = ["none", "corrupt", "staging", "assets_verified", "app_prepared"]
        let slot = ScreenUIOTASlotObservation(slot: fault == "slot" ? "ota_0" : "ota_1",
            phase: emptyTarget ? "none" : phases.contains(fault) ? fault : "aborted",
            bundleID: emptyTarget ? nil : hash("bundle", bundle.bundleID),
            appSHA256: emptyTarget ? nil : hash("app_sha", record.imageSHA256),
            assetSHA256: emptyTarget ? nil : hash("asset_sha", bundle.resources.sha256),
            assetByteCount: emptyTarget ? 0 : fault == "asset_size" ? 511 : 512)
        let observation = ScreenFirmwareDeviceObservation(bindingGeneration: .init(rawValue: 4),
            applicationName: fault == "missing_project" ? nil : fault == "project" ? "other" : "lvgl_demo_v9",
            version: "0.3.53", runningPartition: fault == "running" ? "ota_1" : "ota_0",
            configuredPartition: fault == "configured" ? "ota_1" : "ota_0",
            health: fault == "missing_health" ? nil : .init(state: fault == "health" ? "pending_verify" : "valid",
                pendingVerify: fault == "pending", otaActive: fault == "busy"),
            elfSHA256: hash("elf", bundle.originalELFSHA256), uiOTASlots: fault == "missing" ? nil : [slot])
        let endpoint = DeviceEndpointSnapshot(
            descriptor: .init(logicalEndpointID: .init(rawValue: "primary-screen"), role: .screen),
            bindingGeneration: .init(rawValue: fault == "stale_binding" ? 5 : 4), status: .ready)
        transfer = AbortTransfer()
        coordinator = ScreenFirmwareUpdateCoordinator(transfer: transfer, deviceInspector: AbortInspector(observation: observation),
            activationJournal: journal, currentScreenEndpoint: { endpoint },
            activationReconciliationDelayNanoseconds: 1_000_000,
            sleep: { _ in })
    }

    func remove() { try? FileManager.default.removeItem(at: directory) }
}

private struct AbortInspector: ScreenFirmwareDeviceInspector {
    let observation: ScreenFirmwareDeviceObservation
    func queryRunningFirmwareVersion() async throws -> String { throw ScreenFirmwareDeviceInspectionError.deviceNotReady }
    func inspectCurrentDevice() async throws -> ScreenFirmwareDeviceObservation { observation }
}

actor AbortTransfer: ScreenFirmwareTransferPort {
    var calls = 0
    func prepare(image: ScreenFirmwareImageArtifact,
                 progress: @escaping @Sendable (ScreenFirmwareTransferProgress) async -> Void) async throws -> ScreenFirmwarePreparedTransfer {
        calls += 1
        throw ScreenFirmwareUpdateError.transferFailed("Reconciliation must not prepare a transfer")
    }
    func sendActivationEnd() async throws {
        calls += 1
        throw ScreenFirmwareUpdateError.transferFailed("Reconciliation must not send END")
    }
    func release() async { calls += 1 }
}
