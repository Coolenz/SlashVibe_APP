import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// UI phase of the firmware update page (a pure projection derived from DeviceFirmwarePresentation).
/// The source of truth for the pre-segment (manifest verdict + staged download) is in DeviceFirmwareRemotePlanSnapshot;
/// the source of truth for the install segment is in DeviceFirmwareWorkflowSnapshot.
public enum FirmwareUpdatePresentationPhase: Hashable, Sendable {
    /// Not checked: no live-read check has been initiated yet (page opened awaiting the automatic check, or yielding during voice activity).
    case notChecked
    /// Checking: an optimistic UI state (the model sets it during the refreshLive() await), covering
    /// both the three-target probing and the manifest verdict.
    case checking
    /// Screen (P4) offline — the only whole-page state. TX/RX both bridge through P4, so when P4 is absent nothing is known about them,
    /// and "not connected" is not shown per target to avoid misleading (the controller may be plugged in on the Screen just fine).
    case deviceNotConnected
    /// Online check unavailable (not logged in / offline / server fault).
    case unavailable
    case upToDate
    case requiresAppUpdate(minAppVersion: String)
    /// There is outstanding debt, awaiting the user's one-tap execution (staged download + install). Whether it is tappable is decided by the snapshot's
    /// installableTargets (owing ∩ connected); owing targets that are not connected are only hinted in the version column.
    case available
    /// Staged download in progress (first half of the progress bar, 0–0.5).
    case staging
    case stagingFailed(description: String, retryable: Bool)
    // Install segment: projected from the workflow snapshot.
    case preparing
    /// Waiting for P4's USB Host to enumerate the controller (≤ settle time); this is hardware enumeration time, not waiting for the user to plug in a device.
    case waitingForController
    case installing
    /// Post-install verification (confirmation segment).
    case verifying
    case succeeded
    /// Undecided handoff: this round's wait has closed but the conclusion is not settled (waiting for the device to reboot into effect, device self-attestation, or not yet observable),
    /// the journal is kept, and it is checked automatically on reconnect or recheck. Not a failure; no failure diagnosis.
    case pendingRestart
    /// Incomplete: the install conclusion is not in effect, rolled back, or aborted. The action is uniformly retry.
    case failed
}
