import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Per-target verdict result before install.
public enum DeviceFirmwareInstallDecision: Sendable, Equatable {
    case install
    /// Reported version is parseable and ≥ candidate: no re-flash, no downgrade.
    case alreadyCurrent
}

/// Per-target version verdict before install, answering only "whether to flash". A missing or unparseable reported version → install: flashing is allowed as long as the device is online,
/// and whether it is owing was already decided by the planning layer from local records. Whether connected is not judged here (the executor filters by the connection snapshot).
/// An invalid candidate image version is an image contract problem and throws explicitly rather than being let through.
public enum DeviceFirmwareVersionPolicy {
    /// Guard against re-flashing on the single-target direct-install path: when the reported version is parseable, same-version/downgrade is refused — the resource package binding requires an App version bump,
    /// and the same-version App must not re-flash resources. The caller is responsible for first judging "reported unparseable = let through".
    public static func requireNewerP4(candidate: String, running: String) throws {
        guard let lhs = P4FirmwareVersion(string: candidate), let rhs = P4FirmwareVersion(string: running) else {
            throw invalid("Cannot compare P4 version '\(candidate)' with '\(running)'; expected numeric major.minor.patch.")
        }
        guard lhs > rhs else {
            throw invalid("P4 installation rejected: image version \(candidate) must be newer than device version \(running).")
        }
    }

    public static func decision(
        image: DeviceFirmwareImageMetadata,
        observation: DeviceFirmwareUpdateSnapshot
    ) throws -> DeviceFirmwareInstallDecision {
        guard image.target == observation.target else { throw invalid("Firmware target does not match the inspected device.") }
        if image.target == .p4 {
            guard let candidate = P4FirmwareVersion(string: image.version) else {
                throw invalid("Cannot compare P4 version '\(image.version)'; expected numeric major.minor.patch.")
            }
            guard let running = observation.inspection?.observation.version.flatMap(P4FirmwareVersion.init(string:)) else {
                return .install
            }
            return candidate > running ? .install : .alreadyCurrent
        }
        guard let candidate = image.revision, candidate > 0 else {
            throw invalid("\(image.target.rawValue.uppercased()) image declares no revision.")
        }
        guard let running = observation.observation, running.isRunning, running.revision > 0 else { return .install }
        return candidate > running.revision ? .install : .alreadyCurrent
    }

    private static func invalid(_ reason: String) -> DeviceFirmwareUpdateError { .invalidRequest(reason) }
}
