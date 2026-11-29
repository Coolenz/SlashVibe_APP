import AppKit
import Foundation
import SlashVibeDeviceProtocols
import SlashVibeDomain

@MainActor
public final class FrontmostApplicationTracker: NSObject, ExternalApplicationFocusPort {
    private var lastExternalApplication: NSRunningApplication?
    private var recentExternalProcessIDs: [pid_t] = []
    /// pids for which Electron AX has already been pre-activated (activation is kept and not restored; dedup avoids setting it repeatedly on switches).
    private var axPreActivationRequestedPids: Set<pid_t> = []

    public override init() {
        super.init()

        NSWorkspace.shared.notificationCenter.addObserver(
            self,
            selector: #selector(handleActivation(_:)),
            name: NSWorkspace.didActivateApplicationNotification,
            object: nil
        )

        if let frontmost = NSWorkspace.shared.frontmostApplication,
           frontmost.bundleIdentifier != Bundle.main.bundleIdentifier {
            lastExternalApplication = frontmost
            markRecent(frontmost.processIdentifier)
            preactivateElectronAX(processIdentifier: frontmost.processIdentifier)
        }
    }

    deinit {
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    @objc
    private func handleActivation(_ notification: Notification) {
        guard
            let app = notification.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication,
            let currentBundleID = Bundle.main.bundleIdentifier
        else {
            return
        }

        if app.bundleIdentifier != currentBundleID {
            lastExternalApplication = app
            markRecent(app.processIdentifier)
            preactivateElectronAX(processIdentifier: app.processIdentifier)
        }
    }

    /// Electron pre-activation: set AXEnhancedUserInterface as soon as the frontmost app switches, so that when the user speaks
    /// the Chromium tree is already active (about 3s) and the first dictation can read the AX context.
    /// Setting it on native apps has no side effects (most return NotImplemented with no internal effect).
    // The system call is injected so it can be verified that an unauthorized attempt does not consume that process's first pre-activation chance.
    func preactivateElectronAX(
        processIdentifier: pid_t,
        isTrusted: () -> Bool = { AccessibilityPermissionManager.isTrusted() },
        request: (pid_t) -> AXError = { AccessibilityPermissionManager.setEnhancedUserInterface(processIdentifier: $0) }
    ) {
        guard !axPreActivationRequestedPids.contains(processIdentifier) else { return }
        guard isTrusted() else {
            SlashVibeLog.log("electron AX pre-activation pid=\(processIdentifier) reason=permission_denied", category: .voice)
            return
        }
        let status = request(processIdentifier)
        // What is marked is "requested", not "AX tree ready"; NotImplemented may also have taken effect inside the target.
        axPreActivationRequestedPids.insert(processIdentifier)
        SlashVibeLog.log("electron AX pre-activation pid=\(processIdentifier) status=\(status.rawValue)", category: .voice)
    }

    public func activateLastExternalApplication() -> Bool {
        guard let application = lastExternalApplication else {
            return false
        }

        return activateRunningApplication(application)
    }

    public func activate(processIdentifier: pid_t) -> Bool {
        guard let application = application(processIdentifier: processIdentifier) else {
            return false
        }

        if isSelf(application) {
            return activateSelf()
        }

        lastExternalApplication = application
        markRecent(processIdentifier)
        return activateRunningApplication(application)
    }

    /// Prefer `NSWorkspace.openApplication` — on macOS 14+ `activate(options:
    /// .activateIgnoringOtherApps)` is ignored, and cooperative `activate()` fails
    /// when SlashVibe is not frontmost (typical after a terminal jump).
    private func activateRunningApplication(_ application: NSRunningApplication) -> Bool {
        guard !application.isTerminated else {
            return false
        }

        if let bundleID = application.bundleIdentifier,
           let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            let configuration = NSWorkspace.OpenConfiguration()
            configuration.activates = true
            NSWorkspace.shared.openApplication(at: url, configuration: configuration)
            return true
        }

        return application.activate()
    }

    private func isSelf(_ application: NSRunningApplication) -> Bool {
        application.processIdentifier == ProcessInfo.processInfo.processIdentifier
            || application.bundleIdentifier == Bundle.main.bundleIdentifier
    }

    /// Bring SlashVibe back after a terminal jump. `openApplication` on our own
    /// bundle is unreliable for accessory/menu-bar apps; activate + raise a
    /// visible keyable window (typically Home) instead.
    private func activateSelf() -> Bool {
        NSApp.activate(ignoringOtherApps: true)
        if let window = NSApp.windows.first(where: { $0.isVisible && $0.canBecomeKey }) {
            window.makeKeyAndOrderFront(nil)
        }
        return true
    }

    public func captureExternalProcessIdentifier(beforeOpening anchor: JumpAnchor) -> pid_t? {
        captureExternalProcessIdentifier(
            excludingBundleIdentifiers: JumpAnchorDestination.bundleIdentifiers(for: anchor)
        )
    }

    private func captureExternalProcessIdentifier(
        excludingBundleIdentifiers: Set<String>
    ) -> pid_t? {
        // Include SlashVibe when the home window (or any of our UI) is frontmost;
        // otherwise jump→LIST restore could never return to this app.
        // Skip the jump destination (e.g. Codex already frontmost) so restore
        // does not no-op back onto the same terminal host.
        if let frontmost = NSWorkspace.shared.frontmostApplication,
           !frontmost.isTerminated,
           !isExcluded(frontmost, excludingBundleIdentifiers: excludingBundleIdentifiers) {
            return frontmost.processIdentifier
        }

        for processIdentifier in recentExternalProcessIDs {
            guard let application = NSRunningApplication(processIdentifier: processIdentifier),
                  !application.isTerminated,
                  !isExcluded(application, excludingBundleIdentifiers: excludingBundleIdentifiers) else {
                continue
            }
            return processIdentifier
        }

        if let lastExternalApplication,
           !lastExternalApplication.isTerminated,
           !isExcluded(lastExternalApplication, excludingBundleIdentifiers: excludingBundleIdentifiers) {
            return lastExternalApplication.processIdentifier
        }
        return nil
    }

    private func isExcluded(
        _ application: NSRunningApplication,
        excludingBundleIdentifiers: Set<String>
    ) -> Bool {
        guard !excludingBundleIdentifiers.isEmpty,
              let bundleIdentifier = application.bundleIdentifier else {
            return false
        }
        return excludingBundleIdentifiers.contains(bundleIdentifier)
    }

    public func application(processIdentifier: pid_t) -> NSRunningApplication? {
        if let lastExternalApplication,
           lastExternalApplication.processIdentifier == processIdentifier {
            return lastExternalApplication
        }

        return NSRunningApplication(processIdentifier: processIdentifier)
    }

    public func lastExternalProcessIdentifier() -> pid_t? {
        lastExternalApplication?.processIdentifier
    }

    public func recentExternalApplications() -> [NSRunningApplication] {
        recentExternalProcessIDs.compactMap { processIdentifier in
            guard let application = NSRunningApplication(processIdentifier: processIdentifier) else {
                return nil
            }
            guard !application.isTerminated else {
                return nil
            }
            guard application.bundleIdentifier != Bundle.main.bundleIdentifier else {
                return nil
            }
            return application
        }
    }

    private func markRecent(_ processIdentifier: pid_t) {
        recentExternalProcessIDs.removeAll { $0 == processIdentifier }
        recentExternalProcessIDs.insert(processIdentifier, at: 0)
        if recentExternalProcessIDs.count > 24 {
            recentExternalProcessIDs.removeLast(recentExternalProcessIDs.count - 24)
        }
    }
}
