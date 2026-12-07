import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// The verdict of one device observation on a pending install intent. The conclusion is derived only from device facts and does not read host history.
public enum ScreenFirmwareActivationVerdict: Sendable, Equatable {
    /// The new image runs in the target slot, with version, partition, health and resource evidence all present.
    case installed
    /// END has been committed and boot points to the target slot, awaiting reboot to take effect.
    case awaitingRestart
    /// The new image failed to boot and the bootloader returned to the original slot.
    case rolledBack(targetPartition: String)
    /// The bundle record was abandoned before END: the device is still on the original image and the target slot has no transaction.
    case abortedBeforeActivation(targetPartition: String)
    /// This install did not take effect and can be reinstalled directly. Two kinds of evidence land here: the device is still running the original image (END not committed),
    /// or the target slot is running but the version/resource evidence does not match (the slot does not hold the one we wanted). A pure App record is judged retryable,
    /// and a bundle record, because the device would refuse to reopen BEGIN, is instead judged undeterminable.
    case notApplied(targetPartition: String, reasons: [String])
    /// The device is still self-verifying (pending verify) or the evidence is self-contradictory; re-read later.
    case inconclusive(reasons: [String])
}

/// Pure function from device facts to install conclusion. No I/O, no host state.
public enum ScreenFirmwareActivationVerifier {
    public static func verdict(
        record: ScreenFirmwareActivationRecord,
        observation: ScreenFirmwareDeviceObservation
    ) -> ScreenFirmwareActivationVerdict {
        if observation.isLegacyFactory {
            return .inconclusive(reasons: [ScreenFirmwareLayoutError.deviceRequiresROMMigration.localizedDescription])
        }
        // Wait for the bootloader to settle before deciding the outcome of a pending self-verification.
        if observation.health?.pendingVerify == true {
            return .inconclusive(reasons: ["OTA health is still pending verification"])
        }

        let failures = evidenceFailures(record: record, observation: observation)
        if failures.isEmpty {
            return .installed
        }
        if observation.runningPartition == record.targetPartition {
            // The target slot is running. Incomplete identity evidence leaves activation inconclusive because the device would reject another BEGIN.
            if record.bundle != nil || (record.imageELFSHA256 != nil && observation.elfSHA256 == nil) {
                return .inconclusive(reasons: failures)
            }
            return .notApplied(targetPartition: record.targetPartition, reasons: failures)
        }
        if observation.configuredPartition == record.targetPartition {
            if record.bundle != nil {
                return .inconclusive(reasons: ["The legacy Screen update is awaiting restart. Reconcile it with the previous compatible software before ROM migration."])
            }
            return .awaitingRestart
        }
        if confirmsRollback(record: record, observation: observation) {
            return .rolledBack(targetPartition: record.targetPartition)
        }
        if confirmsAbort(record: record, observation: observation) {
            return .abortedBeforeActivation(targetPartition: record.targetPartition)
        }
        // The device transaction of a bundle install differs from a pure App install: the device refuses to reopen BEGIN while the transaction is unreconciled.
        // With insufficient evidence keep the intent and leave it to the next observation; a pure App install has no such constraint and is judged "not in effect" directly.
        if record.bundle != nil {
            return .inconclusive(reasons: failures)
        }
        return .notApplied(
            targetPartition: record.targetPartition,
            reasons: heldBackReasons(record: record, observation: observation)
        )
    }

    static func evidenceFailures(
        record: ScreenFirmwareActivationRecord,
        observation: ScreenFirmwareDeviceObservation
    ) -> [String] {
        var failures: [String] = []
        if observation.applicationName == nil {
            failures.append("application identity is missing")
        } else if observation.applicationName != record.imageProjectName {
            failures.append("application identity does not match the selected image")
        }
        if observation.version != record.imageVersion {
            failures.append("version does not match \(record.imageVersion)")
        }
        if observation.runningPartition != record.targetPartition {
            failures.append("running partition does not match \(record.targetPartition)")
        }
        if observation.configuredPartition != record.targetPartition {
            failures.append("configured partition does not match \(record.targetPartition)")
        }
        if let elf = record.imageELFSHA256 ?? record.bundle?.appELFSHA256, observation.elfSHA256 != elf {
            failures.append("App ELF SHA-256 does not match")
        }
        if let bundle = record.bundle {
            if !bundle.activationEndAttempted { failures.append("bundle activation END was not attempted") }
            if let assets = observation.uiAssets {
                if assets.partition != bundle.targetAssetsPartition || assets.byteCount != bundle.resources.byteCount
                    || assets.sha256 != bundle.resources.sha256 || assets.schema != bundle.resources.schema
                    || assets.packVersion != bundle.resources.packVersion || assets.bundleID != bundle.bundleID
                    || !assets.ready || !assets.verified {
                    failures.append("active UI resources do not match the verified bundle")
                }
            } else { failures.append("UI resource identity is missing") }
            if let slot = observation.uiOTASlots?.first(where: { $0.slot == record.targetPartition }) {
                if slot.phase != "app_prepared" || slot.bundleID != bundle.bundleID
                    || slot.appSHA256 != record.imageSHA256 || slot.assetSHA256 != bundle.resources.sha256
                    || slot.assetByteCount != bundle.resources.byteCount {
                    failures.append("persistent App/resource binding does not match")
                }
            } else { failures.append("persistent resource transaction evidence is missing") }
        }
        guard let health = observation.health else {
            failures.append("OTA health is missing")
            return failures
        }
        if health.state.lowercased() != "valid" {
            failures.append("OTA health state is not valid")
        }
        return failures
    }

    /// The device has never booted the new image: boot still points to the original slot and there is no rollback record.
    private static func heldBackReasons(
        record: ScreenFirmwareActivationRecord,
        observation: ScreenFirmwareDeviceObservation
    ) -> [String] {
        var reasons = [
            "boot still points to \(observation.runningPartition)",
            "device runs \(observation.applicationName ?? "unknown") \(observation.version ?? "unknown version")"
        ]
        if let health = observation.health, health.recovered {
            reasons.append("device recovered from an invalid OTA partition")
        }
        if let state = observation.health?.state, state.lowercased() != "valid" {
            reasons.append("OTA health state is \(state)")
        }
        if record.bundle == nil {
            reasons.append("target partition \(record.targetPartition) was never activated")
        }
        return reasons
    }

    private static func confirmsRollback(
        record: ScreenFirmwareActivationRecord,
        observation: ScreenFirmwareDeviceObservation
    ) -> Bool {
        if let bundle = record.bundle {
            guard bundle.activationEndAttempted,
                  let slot = observation.uiOTASlots?.first(where: { $0.slot == record.targetPartition }),
                  slot.bundleID == bundle.bundleID, slot.appSHA256 == record.imageSHA256,
                  slot.assetSHA256 == bundle.resources.sha256 else { return false }
        }
        guard let health = observation.health, health.recovered, !health.pendingVerify else { return false }
        return observation.applicationName == record.imageProjectName
            && health.state.lowercased() == "valid"
            && health.lastInvalidPartition == record.targetPartition
            && observation.runningPartition == observation.configuredPartition
            && ["ota_0", "ota_1"].contains(observation.runningPartition)
            && observation.runningPartition != record.targetPartition
    }

    /// A local record was persisted before BEGIN was sent. If the device is still the original healthy image and the target slot is explicitly empty,
    /// there is no transaction that can be activated, and a retry after failure is allowed; a none carrying old bundle info or a write in progress does not count.
    private static func confirmsAbort(
        record: ScreenFirmwareActivationRecord,
        observation: ScreenFirmwareDeviceObservation
    ) -> Bool {
        guard let bundle = record.bundle, !bundle.activationEndAttempted,
              ["ota_0", "ota_1"].contains(bundle.originalRunningPartition),
              bundle.originalRunningPartition == bundle.originalConfiguredPartition,
              observation.runningPartition == bundle.originalRunningPartition,
              observation.configuredPartition == bundle.originalConfiguredPartition,
              observation.runningPartition != record.targetPartition,
              observation.applicationName == record.imageProjectName,
              observation.elfSHA256 == bundle.originalELFSHA256,
              let health = observation.health, health.state.lowercased() == "valid",
              !health.pendingVerify, health.otaActive != true,
              let slots = observation.uiOTASlots,
              slots.filter({ $0.slot == record.targetPartition }).count == 1,
              let target = slots.first(where: { $0.slot == record.targetPartition }) else {
            return false
        }
        if target.phase == "none" {
            return target.bundleID == nil && target.appSHA256 == nil
                && target.assetSHA256 == nil && target.assetByteCount == 0
        }
        return target.phase == "aborted"
            && target.bundleID == bundle.bundleID
            && target.appSHA256 == record.imageSHA256
            && target.assetSHA256 == bundle.resources.sha256
            && target.assetByteCount == bundle.resources.byteCount
    }
}
