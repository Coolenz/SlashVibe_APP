import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

public enum DeviceFirmwarePresentation {

    /// Leaving idle puts the workflow into the install-segment presentation; returning to idle (after refresh) falls back to the pre-segment.
    /// Screen offline takes priority over the upToDate / available verdict presentation; requiresAppUpdate and staging failure
    /// each have a more specific next step and are not overridden by the whole-page not-connected state.
    public static func project(
        remote: DeviceFirmwareRemotePlanSnapshot,
        workflow: DeviceFirmwareWorkflowSnapshot,
        isChecking: Bool,
        servicesActive: Bool
    ) -> FirmwareUpdatePresentationPhase {
        if workflow.phase != .idle {
            return installStage(workflow)
        }
        if remote.status == .staging { return .staging }
        if isChecking { return .checking }
        let screenOffline = remote.probes?.p4.isConnected == false
        switch remote.status {
        case .notChecked: return servicesActive ? .notChecked : .unavailable
        case .manifestUnavailable: return .unavailable
        case .upToDate: return screenOffline ? .deviceNotConnected : .upToDate
        case .update, .staged: return screenOffline ? .deviceNotConnected : .available
        case .requiresAppUpdate(let minAppVersion): return .requiresAppUpdate(minAppVersion: minAppVersion)
        case .staging: return .staging
        case .failed(let description, let retryable):
            return .stagingFailed(description: description, retryable: retryable)
        }
    }

    /// Current state of each target in the version area; only actual reports count, and local records are not used to pose as device reality.
    public static func readout(_ target: DeviceFirmwareTarget, probes: DeviceFirmwareProbes?) -> FirmwareTargetReadout {
        guard let probes else { return .notProbed }
        switch target {
        case .p4: return describe(probes.p4) { $0.text }
        case .tx: return describe(probes.tx) { $0.text }
        case .rx: return describe(probes.rx) { $0.text }
        }
    }

    private static func describe<Version>(
        _ probe: DeviceFirmwareTargetProbe<Version>, text: (Version) -> String
    ) -> FirmwareTargetReadout {
        switch probe {
        case .notConnected: return .notConnected
        case .connected(nil): return .versionUnknown
        case .connected(let version?): return .version(text(version))
        }
    }

    /// Normalized value of the single progress bar: staged download takes the first half (0–0.5), and the install segment takes the second half (0.5–1).
    /// The install segment prefers the workflow's byte-weighted unified progress (which already includes staged on-disk bytes, starting at 0.5);
    /// when weights are unknown it falls back to target counts, consistent with the display-layer fallback contract of unifiedProgress.
    public static func progress(
        remote: DeviceFirmwareRemotePlanSnapshot,
        workflow: DeviceFirmwareWorkflowSnapshot,
        phase: FirmwareUpdatePresentationPhase
    ) -> Double? {
        switch phase {
        case .staging:
            guard remote.stagedTotalBytes > 0 else { return 0 }
            return min(0.5, Double(remote.stagedBytes) / Double(remote.stagedTotalBytes) * 0.5)
        case .preparing, .waitingForController, .installing, .verifying:
            if let unified = workflow.unifiedProgress {
                return min(1, 0.5 + unified * 0.5)
            }
            let total = max(workflow.plannedTargets.count, 1)
            return min(1, 0.5 + Double(workflow.completedTargets.count) / Double(total) * 0.5)
        default:
            return nil
        }
    }

    private static func installStage(_ snapshot: DeviceFirmwareWorkflowSnapshot) -> FirmwareUpdatePresentationPhase {
        // requiresReconciliation means the install intent is undecided (journal kept, conclusion left to the next observation),
        // not a failure; the failure page carries only terminal states where the device has given a clear negative conclusion.
        if snapshot.failure?.requiresReconciliation == true
            || snapshot.currentUpdate?.failure?.requiresReconciliation == true {
            return .pendingRestart
        }
        switch snapshot.phase {
        case .preparing: return .preparing
        case .waitingForController: return .waitingForController
        case .installing:
            switch snapshot.currentUpdate?.phase {
            case .confirming, .succeeded: return .verifying
            case .transferring: return .installing
            case .outcomeUnknown: return .pendingRestart
            case .preparing, .idle, nil: return .preparing
            case .failed: return .failed
            }
        case .succeeded: return .succeeded
        case .outcomeUnknown: return .pendingRestart
        case .failed: return .failed
        case .idle: return .preparing
        }
    }
}
