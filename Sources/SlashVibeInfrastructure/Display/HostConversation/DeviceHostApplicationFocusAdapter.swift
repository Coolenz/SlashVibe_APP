import AppKit
import Foundation
import SlashVibeDomain
import SlashVibeDeviceProtocols

/// Screen-specific return behavior; ordinary app focus tracking is unchanged.
@MainActor
public final class DeviceHostApplicationFocusAdapter: HostApplicationFocusPort {
    public init() {}

    public func captureExternalProcessIdentifier(beforeOpening anchor: JumpAnchor) throws(HostApplicationFocusError) -> pid_t {
        guard let app = NSWorkspace.shared.frontmostApplication, !app.isTerminated else {
            throw .applicationUnavailable
        }
        return app.processIdentifier
    }

    public func activate(processIdentifier: pid_t) throws(HostApplicationFocusError) {
        guard let app = NSRunningApplication(processIdentifier: processIdentifier), !app.isTerminated else {
            throw .applicationUnavailable
        }
        if NSWorkspace.shared.frontmostApplication?.processIdentifier == processIdentifier { return }
        if processIdentifier == ProcessInfo.processInfo.processIdentifier {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.isVisible && $0.canBecomeKey }?.makeKeyAndOrderFront(nil)
        } else if let url = app.bundleURL {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
        } else if !app.activate() {
            throw .activationFailed
        }
    }
}
