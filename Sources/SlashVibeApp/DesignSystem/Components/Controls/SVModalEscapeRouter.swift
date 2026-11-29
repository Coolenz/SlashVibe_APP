import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

/// Esc entry for NightModal. Controls inside the dialog are all `focusable(false)`; when no SwiftUI view in the window has focus
/// (e.g. focus falls back to the window itself after the system file picker closes), `onExitCommand` does not receive cancelOperation.
/// Here Esc is intercepted per window at the app's event dispatch and handed to that window's topmost dialog, going through the same onClose as the close button.
/// After a modal panel such as the system file picker closes, the main window may temporarily not be the key window; the Esc event then carries no window and is handled as the main window.
@MainActor
final class SVModalEscapeRouter {
    static let shared = SVModalEscapeRouter()

    static let escapeKeyCode: UInt16 = 53

    private final class WeakAnchor {
        weak var view: SVModalEscapeAnchorView?
        init(_ view: SVModalEscapeAnchorView) { self.view = view }
    }

    /// Ordered by the sequence they were attached to the window: a later dialog sits on top (a confirmation layer later than the edit dialog below it).
    private var anchors: [WeakAnchor] = []
    private var monitor: Any?

    func register(_ anchor: SVModalEscapeAnchorView) {
        unregister(anchor)
        anchors.append(WeakAnchor(anchor))
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let consumed = MainActor.assumeIsolated { SVModalEscapeRouter.shared.consumes(event) }
            return consumed ? nil : event
        }
    }

    func unregister(_ anchor: SVModalEscapeAnchorView) {
        anchors.removeAll { $0.view == nil || $0.view === anchor }
        guard anchors.isEmpty, let monitor else { return }
        NSEvent.removeMonitor(monitor)
        self.monitor = nil
    }

    /// Returns true to mean Esc was consumed by a dialog. `onEscape == nil` (saving, importing) also consumes it,
    /// to prevent Esc from reaching a lower dialog or the page.
    /// `fallbackWindow` is used only when the event carries no window.
    func consumes(_ event: NSEvent, fallbackWindow: @autoclosure () -> NSWindow? = NSApp.mainWindow) -> Bool {
        guard event.type == .keyDown, event.keyCode == Self.escapeKeyCode,
              event.modifierFlags.intersection([.command, .option, .control, .shift]).isEmpty,
              let window = event.window ?? fallbackWindow(), window.attachedSheet == nil
        else { return false }
        // Esc during IME composition only cancels the composition and is handed back to text input.
        if let client = window.firstResponder as? NSTextInputClient, client.hasMarkedText() { return false }
        anchors.removeAll { $0.view == nil }
        guard let anchor = anchors.last(where: { $0.view?.window === window })?.view else { return false }
        anchor.onEscape?()
        return true
    }
}
