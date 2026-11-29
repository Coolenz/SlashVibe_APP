import AppKit
import SlashVibeDeviceProtocols

/// Window-lifecycle-driven activation policy (AccountPilot pattern).
///
/// Promotes to `.regular` when any main-capable window is visible; demotes to `.accessory`
/// when none remain. Never called from MenuBarExtra button actions.
@MainActor
final class ActivationPolicyController {
    private weak var shell: ApplicationShell?
    private var observers: [NSObjectProtocol] = []

    init(shell: ApplicationShell) {
        self.shell = shell
    }

    func start() {
        recompute()
        let notificationCenter = NotificationCenter.default
        let names: [Notification.Name] = [
            NSWindow.didBecomeMainNotification,
            NSWindow.didBecomeKeyNotification,
            NSWindow.willCloseNotification,
        ]

        for name in names {
            let token = notificationCenter.addObserver(
                forName: name,
                object: nil,
                queue: .main
            ) { [weak self] notification in
                let closingWindow: NSWindow? = name == NSWindow.willCloseNotification
                    ? notification.object as? NSWindow
                    : nil
                MainActor.assumeIsolated {
                    self?.recompute(excluding: closingWindow)
                }
            }
            observers.append(token)
        }
    }

    func recompute(excluding closingWindow: NSWindow? = nil) {
        guard let shell, shell.phase == .running else { return }
        let hasMainWindow = Self.hasVisibleMainWindow(
            in: NSApp.windows,
            excluding: closingWindow
        )
        shell.applyActivationPolicy(hasMainWindow: hasMainWindow)
    }

    static func hasVisibleMainWindow(
        in windows: [NSWindow],
        excluding closingWindow: NSWindow?
    ) -> Bool {
        windows.contains { window in
            window !== closingWindow &&
                !(window is NSPanel) &&
                window.isVisible &&
                window.canBecomeMain
        }
    }
}
