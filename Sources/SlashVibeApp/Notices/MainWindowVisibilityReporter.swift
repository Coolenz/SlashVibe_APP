import AppKit
import SwiftUI

/// Determines whether the main window is "visible to the user right now", so floating notices can decide between popping up immediately and holding:
/// the window is on screen, not minimized, not fully covered, and SlashVibe is the frontmost app.
/// When the window is closed (only the menu bar remains), the view disappears with the window and reports not visible.
struct MainWindowVisibilityReporter: NSViewRepresentable {
    let onChange: (Bool) -> Void

    func makeNSView(context: Context) -> ReporterView {
        let view = ReporterView()
        view.onChange = onChange
        return view
    }

    func updateNSView(_ nsView: ReporterView, context: Context) {
        nsView.onChange = onChange
    }

    static func dismantleNSView(_ nsView: ReporterView, coordinator: ()) {
        nsView.stopObserving()
        nsView.onChange?(false)
    }

    final class ReporterView: NSView {
        var onChange: ((Bool) -> Void)?
        private var observers: [NSObjectProtocol] = []

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            stopObserving()
            guard let window else {
                onChange?(false)
                return
            }
            let center = NotificationCenter.default
            let windowEvents: [Notification.Name] = [
                NSWindow.didChangeOcclusionStateNotification,
                NSWindow.didMiniaturizeNotification,
                NSWindow.didDeminiaturizeNotification,
                NSWindow.didBecomeKeyNotification,
            ]
            for name in windowEvents {
                observers.append(center.addObserver(forName: name, object: window, queue: .main) { [weak self] _ in
                    self?.report()
                })
            }
            for name in [NSApplication.didBecomeActiveNotification, NSApplication.didResignActiveNotification] {
                observers.append(center.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                    self?.report()
                })
            }
            report()
        }

        func stopObserving() {
            observers.forEach(NotificationCenter.default.removeObserver)
            observers.removeAll()
        }

        private func report() {
            guard let window else {
                onChange?(false)
                return
            }
            let visible = NSApp.isActive && window.isVisible && !window.isMiniaturized
                && window.occlusionState.contains(.visible)
            onChange?(visible)
        }
    }
}
