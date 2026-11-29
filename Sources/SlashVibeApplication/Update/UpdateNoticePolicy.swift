import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Candidate for the update reminder bubble. identity is the cross-launch "once per version" dedup key:
/// the app uses the updatable version number, firmware uses the remote update package setID; once the user ignores it, the same identity does not pop up automatically again.
public struct UpdateBadgeNotice: Equatable, Sendable {
    public let kind: UpdateBadgeKind
    public let identity: String
    /// Updatable version number of the app update; firmware arbitration has no single user-facing version string, so it is left empty.
    public let versionText: String

    public init(kind: UpdateBadgeKind, identity: String, versionText: String) {
        self.kind = kind
        self.identity = identity
        self.versionText = versionText
    }
}

/// Reminder arbitration (pure function): ownership follows UpdateBadgeArbitration (app first); a candidate is produced only in the
/// phase where "a new version has just become available" -- .available for the app, remote arbitration .update for firmware.
/// Later phases such as download / staging / install belong to a flow the user has already engaged with and no longer pop up automatically.
public enum UpdateNoticePolicy {

    public static func evaluate(
        badge: UpdateBadgeKind?,
        softwarePhase: SoftwareUpdatePhase,
        availableVersion: String,
        remoteStatus: DeviceFirmwareRemotePlanStatus
    ) -> UpdateBadgeNotice? {
        switch badge {
        case .app:
            guard softwarePhase == .available, !availableVersion.isEmpty else { return nil }
            return UpdateBadgeNotice(kind: .app, identity: "app:\(availableVersion)", versionText: availableVersion)
        case .firmware:
            guard case .update(let setID, _) = remoteStatus else { return nil }
            return UpdateBadgeNotice(kind: .firmware, identity: "firmware:\(setID)", versionText: "")
        case nil:
            return nil
        }
    }
}
