import Foundation
import SlashVibeApplication
import SlashVibeDomain
import SlashVibeDeviceProtocols
import Testing

/// Decision table from activation observation → ruling: under the same record, each device observation maps to exactly one ruling.
@Suite
struct ScreenFirmwareActivationVerifierTests {
    @Test(arguments: verifierRows)
    func verdictTable(
        name: String,
        observation: ScreenFirmwareDeviceObservation,
        expected: String,
        target: String?
    ) {
        let verdict = ScreenFirmwareActivationVerifier.verdict(
            record: verifierRecord(), observation: observation)
        switch expected {
        case "installed":
            #expect(verdict == .installed, "\(name)")
        case "awaitingRestart":
            #expect(verdict == .awaitingRestart, "\(name)")
        case "inconclusive":
            guard case .inconclusive = verdict else {
                Issue.record("expected inconclusive for \(name), got \(verdict)")
                return
            }
        case "rolledBack":
            #expect(verdict == .rolledBack(targetPartition: target ?? ""), "\(name)")
        default:
            guard case .notApplied(let actualTarget, let reasons) = verdict else {
                Issue.record("expected notApplied for \(name), got \(verdict)")
                return
            }
            if let target {
                #expect(actualTarget == target, "\(name)")
            }
            #expect(!reasons.isEmpty, "\(name)")
        }
    }
}

private let verifierGeneration = EndpointBindingGeneration(rawValue: 7)

private func verifierRecord() -> ScreenFirmwareActivationRecord {
    ScreenFirmwareActivationRecord(
        operationID: UUID(uuidString: "0B5C0C56-3B0A-4E2E-9C1B-9E0A51C4A111")!,
        imageSHA256: String(repeating: "a", count: 64),
        imageProjectName: "lvgl_demo_v9",
        imageVersion: "0.3.145",
        imageByteCount: 2_383_360,
        targetPartition: "ota_1",
        createdAt: Date(timeIntervalSince1970: 100)
    )
}

private func verifierObservation(
    applicationName: String? = "lvgl_demo_v9",
    version: String? = "0.3.145",
    running: String = "ota_1",
    configured: String = "ota_1",
    health: ScreenFirmwareDeviceHealth? = .init(state: "valid", pendingVerify: false)
) -> ScreenFirmwareDeviceObservation {
    ScreenFirmwareDeviceObservation(
        bindingGeneration: verifierGeneration,
        applicationName: applicationName,
        version: version,
        runningPartition: running,
        configuredPartition: configured,
        health: health
    )
}

private let verifierRows: [(String, ScreenFirmwareDeviceObservation, String, String?)] = [
    ("matchingEvidenceInstalls", verifierObservation(), "installed", nil),
    (
        "committedInstallWaitsForRestart",
        verifierObservation(version: "0.3.143", running: "ota_0", configured: "ota_1"),
        "awaitingRestart",
        nil
    ),
    (
        "deviceStillOnOriginalSlotIsRetryable",
        verifierObservation(version: "0.3.143", running: "ota_0", configured: "ota_0"),
        "notApplied",
        "ota_1"
    ),
    (
        "targetSlotWithAnotherImageIsRetryable",
        verifierObservation(version: "0.3.140"),
        "notApplied",
        nil
    ),
    (
        "bootloaderRollbackIsReported",
        verifierObservation(
            version: "0.3.143",
            running: "ota_0",
            configured: "ota_0",
            health: .init(state: "valid", pendingVerify: false, recovered: true,
                          lastInvalidPartition: "ota_1")),
        "rolledBack",
        "ota_1"
    ),
    (
        "legacyFactoryLeavesOutcomeUnresolved",
        verifierObservation(
            applicationName: "slashvibe_recovery",
            version: "0.0.0",
            running: "factory",
            configured: "factory",
            health: .init(state: "factory", pendingVerify: false, recovered: true)),
        "inconclusive",
        nil
    ),
    (
        "pendingVerificationIsInconclusive",
        verifierObservation(health: .init(state: "valid", pendingVerify: true)),
        "inconclusive",
        nil
    ),
    (
        "recoveredWithoutAttributionIsRetryableNotRollback",
        verifierObservation(
            version: "0.3.143",
            running: "ota_0",
            configured: "ota_0",
            health: .init(state: "valid", pendingVerify: false, recovered: true,
                          lastInvalidPartition: "ota_0")),
        "notApplied",
        nil
    ),
]
