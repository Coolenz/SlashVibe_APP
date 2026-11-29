import SlashVibeDomain
import SwiftUI

/// Colors and text for session status. Colors take the main window's semantic tokens (one tier each for day and night), with the same meaning as the device Screen status light:
/// working blue, waiting for you yellow, done green, failed red, idle gray.
extension PresenceStatus {
    var islandStatusColor: Color {
        switch self {
        case .needsApproval, .needsAnswer:
            return Theme.Colors.warning
        case .working:
            return Theme.Colors.meeting
        case .completed:
            return Theme.Colors.logoAccent
        case .failed:
            return Theme.Colors.error
        case .aborted, .ready:
            // An interruption is presented as IDLE: the same color as ready, without showing "Interrupted".
            return Theme.Colors.textMuted
        }
    }

    var islandBadgeTitle: String {
        switch self {
        case .needsApproval: return AppCopy.islandApprove
        case .needsAnswer: return AppCopy.islandStatusAnswer
        case .working: return AppCopy.islandStatusWorking
        case .completed: return AppCopy.islandDone
        case .failed: return AppCopy.islandStatusFailed
        case .aborted: return AppCopy.islandStatusIdle
        case .ready: return AppCopy.islandStatusReady
        }
    }
}

/// Status dot (same as the plugin management page's `PluginStatusDot`: 6pt).
struct IslandStatusDot: View {
    let color: Color

    var body: some View {
        Circle()
            .fill(color)
            .frame(width: nightScaled(6), height: nightScaled(6))
            .accessibilityHidden(true)
    }
}
