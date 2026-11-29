import AppKit
import SlashVibeApplication
import SlashVibeDomain
import SwiftUI

extension DevicePluginProcessPhase {
    /// The process is running or on its way to running; disabled, on-demand start, and start failure do not count.
    var isRunning: Bool {
        switch self {
        case .launching, .waitingForConnection, .initializing, .running, .restarting: true
        case .disabled, .onDemand, .launchFailed: false
        }
    }
}
