import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp
@testable import SlashVibeInfrastructure
@testable import SlashVibeDeviceClient

@Suite
struct FirmwareFailureDiagnosticsTests {
    private func image() -> DeviceFirmwareImageMetadata {
        .init(target: .p4, productID: "lvgl_demo_v9", version: "0.3.145",
              byteCount: 2_383_360, sha256: "600d14c10fab6d3719206078df2cf2eb1e8e775aa60a1de50428f603443c90bd")
    }

    private func observation() -> ScreenFirmwareDeviceObservation {
        .init(bindingGeneration: .init(rawValue: 4),
              applicationName: "lvgl_demo_v9", version: "0.3.143",
              runningPartition: "ota_0", configuredPartition: "ota_0",
              health: .init(state: "valid", pendingVerify: false, recovered: false))
    }

    private func workflow(
        failure: ScreenFirmwareUpdateFailure,
        screen: ScreenFirmwareUpdateSnapshot? = nil,
        operationID: UUID = UUID(uuidString: "898F2787-F685-484A-99CA-2C4683A45A50")!
    ) -> DeviceFirmwareWorkflowSnapshot {
        var update = DeviceFirmwareUpdateSnapshot(target: .p4, phase: .failed, operationID: operationID, image: image())
        update.failure = failure
        update.screen = screen
        update.inspection = .init(observation: observation(), deviceIdentity: nil,
                                  endpointStatus: nil)
        var snapshot = DeviceFirmwareWorkflowSnapshot()
        snapshot.phase = .failed
        snapshot.currentTarget = .p4
        snapshot.currentUpdate = update
        snapshot.failure = failure
        return snapshot
    }

    @Test func rejectedWriteExposesErrorIdentityAndDeviceLine() throws {
        let failure = ScreenFirmwareUpdateFailure(
            description: "Screen firmware activation did not take effect.",
            requiresReconciliation: false,
            diagnostic: #"ScreenFirmwareMaintenanceTransferError.deviceRejected("ota end failed")"#)
        let report = try #require(FirmwareFailureDiagnosticsBuilder.make(
            workflow: workflow(failure: failure),
            appVersion: "0.3.11", channel: "dev", macOSVersion: "macOS 15.3",
            now: Date(timeIntervalSince1970: 0)))

        #expect(report.kind == .rejected)
        #expect(report.kind.allowsRetry == false)
        let fields = Dictionary(uniqueKeysWithValues: report.fields.map { ($0.key, $0.value) })
        #expect(fields["error"]?.contains("deviceRejected") == true)
        #expect(fields["device"] == "ota end failed")
        #expect(fields["operation"] == "898F2787-F685-484A-99CA-2C4683A45A50")
        #expect(fields["target"]?.contains("ota_1") == false) // there is no partition when the screen snapshot is absent
        #expect(fields["target"]?.contains("0.3.145") == true)
        #expect(fields["running"]?.contains("0.3.143") == true)
        #expect(fields["running"]?.contains("pending_verify=0") == true)
        #expect(fields["app"]?.hasPrefix("v0.3.11 (dev) · macOS 15.3") == true)
    }

    @Test func retryableFailureKeepsTransportCauseAsSecondRow() throws {
        let screen = ScreenFirmwareUpdateSnapshot(
            phase: .failed,
            image: nil,
            progress: nil,
            targetPartition: "ota_1",
            failure: .init(
                description: "Screen firmware ota_1 did not take effect.",
                requiresReconciliation: false,
                diagnostic: "ScreenFirmwareActivationError.activationNotApplied"))
        let failure = ScreenFirmwareUpdateFailure(
            description: "Screen firmware ota_1 did not take effect.",
            requiresReconciliation: false,
            diagnostic: "ScreenFirmwareMaintenanceTransferError.responseTimeout")
        let report = try #require(FirmwareFailureDiagnosticsBuilder.make(
            workflow: workflow(failure: failure, screen: screen),
            appVersion: "0.3.11", channel: "qas", macOSVersion: "macOS 15.3"))

        #expect(report.kind == .incomplete)
        #expect(report.kind.allowsRetry)
        let keys = report.fields.map(\.key)
        #expect(Array(keys.prefix(3)) == ["stage", "error", "cause"])
        #expect(report.fields[1].value.contains("activationNotApplied"))
        #expect(report.fields[2].value.contains("responseTimeout"))
        #expect(report.fields.contains { $0.key == "target" && $0.value.contains("ota_1") })
    }

    /// Cross-layer contract: the classifier matches on the case name in `String(reflecting:)`. Once a Domain error is renamed,
    /// This goes red here first, to prevent the copy and the buttons from being silently misclassified. An empty diagnosis string means "insufficient evidence", not disconnected.
    @Test func classifyMatchesReflectedDomainErrorCases() {
        #expect(FirmwareFailureDiagnosticsBuilder.classify(diagnostics: [""]) == .incomplete)

        #expect(kind(of: ScreenFirmwareMaintenanceTransferError.deviceRejected("ota end failed")) == .rejected)

        #expect(kind(of: ScreenFirmwareMaintenanceTransferError.disconnected("USB removed")) == .disconnected)
        #expect(kind(of: ScreenFirmwareMaintenanceTransferError.responseStreamEnded) == .disconnected)
        #expect(kind(of: ScreenFirmwareDeviceInspectionError.deviceNotReady) == .disconnected)
        #expect(kind(of: ScreenFirmwareDeviceInspectionError.bindingChanged) == .disconnected)
        #expect(kind(of: ScreenFirmwareDeviceInspectionError.maintenanceActive) == .disconnected)

        #expect(kind(of: ScreenFirmwareActivationError.activationNotApplied(
            targetPartition: "ota_1", reasons: ["version mismatch"])) == .incomplete)
        #expect(kind(of: ScreenFirmwareActivationError.activationRolledBack(
            targetPartition: "ota_1")) == .incomplete)
        #expect(kind(of: ScreenFirmwareActivationError.reconciliationInconclusive(["pending"])) == .incomplete)
    }

    private func kind(of error: any Error) -> FirmwareFailureDiagnostics.Kind {
        FirmwareFailureDiagnosticsBuilder.classify(
            diagnostics: [String(reflecting: error)])
    }
}
