import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Kind of owner of the update badge (the update entry icon next to the sidebar avatar).
public enum UpdateBadgeKind: String, Sendable, Equatable {
    case app
    case firmware
}

/// Badge arbitration (pure function):
/// - the app occupies phases {available, downloading, readyToInstall} and takes priority over firmware;
/// - while the app is in an unfinished phase {available...installed (not restarted)}, firmware never lights up, to avoid conflict and confusion;
/// - firmware lights up when "an update is available / staging / staged / retryable failure" or while an install is in progress;
/// - when the update service is not active (not signed in / onboarding not finished), the badge is off entirely.
public enum UpdateBadgeArbitration {

    public static func evaluate(
        servicesActive: Bool,
        softwarePhase: SoftwareUpdatePhase,
        remoteStatus: DeviceFirmwareRemotePlanStatus,
        workflowWorking: Bool
    ) -> UpdateBadgeKind? {
        guard servicesActive else { return nil }
        if appOccupiesBadge(softwarePhase) { return .app }
        guard !isAppUpdateUnfinished(softwarePhase) else { return nil }
        if firmwareDeservesBadge(remoteStatus: remoteStatus, workflowWorking: workflowWorking) {
            return .firmware
        }
        return nil
    }

    private static func appOccupiesBadge(_ phase: SoftwareUpdatePhase) -> Bool {
        switch phase {
        case .available, .downloading, .readyToInstall: true
        default: false
        }
    }

    /// During installing / installed (not restarted) the app badge itself is off, and the firmware badge stays suppressed;
    /// new-version prompts are suppressed in sync (SoftwareUpdateCoordinator.check skips), and resume after restart verification.
    private static func isAppUpdateUnfinished(_ phase: SoftwareUpdatePhase) -> Bool {
        switch phase {
        case .available, .downloading, .readyToInstall, .installing, .installed: true
        default: false
        }
    }

    private static func firmwareDeservesBadge(
        remoteStatus: DeviceFirmwareRemotePlanStatus,
        workflowWorking: Bool
    ) -> Bool {
        switch remoteStatus {
        case .update, .staging, .staged: true
        case .failed(_, let retryable): retryable
        default: workflowWorking
        }
    }
}
