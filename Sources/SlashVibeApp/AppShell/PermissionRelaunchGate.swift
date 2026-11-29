import Foundation
import SlashVibeDeviceProtocols

/// Finish the user's trip to System Settings before restarting the authorized app.
/// Never activates a background app or changes window levels.
@MainActor
final class PermissionRelaunchGate {
    private var pendingReason: String?
    private var delivered = false
    private let relaunch: (String) -> Void

    init(relaunch: @escaping (String) -> Void) {
        self.relaunch = relaunch
    }

    func permissionGranted(reason: String, applicationIsActive: Bool) {
        // AX is read from the current trust state, and event tap install failures are retried, so neither depends on a process restart.
        guard reason == "screen recording", !delivered else { return }
        pendingReason = pendingReason ?? reason
        applicationBecameActive(applicationIsActive: applicationIsActive)
    }

    func applicationBecameActive(applicationIsActive: Bool) {
        guard applicationIsActive, !delivered, let reason = pendingReason else { return }
        pendingReason = nil
        delivered = true
        relaunch(reason)
    }
}
