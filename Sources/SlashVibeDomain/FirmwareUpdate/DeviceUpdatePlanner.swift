import Foundation

/// Pure-function planner: ops declaration (the manifest's first combination) × effective version → outstanding targets. No IO;
/// ordering, connection filtering, installation, verification and recovery all belong to the existing executor (DeviceFirmwareWorkflowCoordinator).
///
/// Effective version = reported ?? local install record. Outstanding = the combination declares the endpoint, and the effective version is missing or lower than declared.
/// A reported version higher than declared is not outstanding (no downgrade). Connection state does not participate in the outstanding verdict — outstanding is a reminder criterion,
/// and a device being offline, faulty or not reporting a version should not make the reminder disappear; whether it can be installed is filtered by the execution layer against the connection snapshot.
///
/// Only the manifest's first combination is taken, with no splicing across combinations: to ship firmware for an endpoint, put it in the same combination.
/// The power-user edition skipping TX is implemented by the ops manifest (the combination carries no TX entry); the client has no release-edition concept.
/// For the rule text see docs/modules/EmbeddedSystemIntegration/update-distribution.md.
public enum DeviceUpdatePlanner {
    public static func plan(manifest: UpdateManifest, appVersion: String,
                            reported: DeviceFirmwareReportedVersions,
                            recorded: DeviceFirmwareReportedVersions) -> DeviceUpdatePlan {
        guard let set = manifest.deviceSets.first else { return .upToDate }

        let targets = DeviceUpdatePlannedTargets(
            p4: set.p4.flatMap { owes($0.version, reported: reported.p4, recorded: recorded.p4) ? $0 : nil },
            tx: set.tx.flatMap { owes($0.version, reported: reported.tx, recorded: recorded.tx) ? $0 : nil },
            rx: set.rx.flatMap { owes($0.version, reported: reported.rx, recorded: recorded.rx) ? $0 : nil })
        guard !targets.isEmpty else { return .upToDate }

        // Gate: the combination requires a higher App version → update the software first.
        if let floor = set.minAppVersion, !isAppVersion(appVersion, atLeast: floor) {
            return .requiresAppUpdate(minAppVersion: floor)
        }
        return .update(setID: set.id, targets: targets)
    }

    private static func owes<Version: Comparable>(_ declared: Version, reported: Version?, recorded: Version?) -> Bool {
        guard let effective = reported ?? recorded else { return true }
        return effective < declared
    }

    /// Gate comparison: major.minor.patch compared numerically segment by segment; a parse failure counts as not satisfied (better to prompt an App upgrade than to let it through blindly).
    /// The App version stays a String (same representation as CFBundleShortVersionString), and the parsing semantics belong to AppVersion.
    private static func isAppVersion(_ current: String, atLeast floor: String) -> Bool {
        guard let lhs = AppVersion(current), let rhs = AppVersion(floor) else { return false }
        return lhs >= rhs
    }
}
