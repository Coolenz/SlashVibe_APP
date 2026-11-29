import AppKit

/// Clicking anywhere in the window outside a text field ends text field editing: by default AppKit does not give up first responder on a blank click,
/// only clicking another focusable control does, so users think the input has not been committed. Here we intercept mouse-down at the app's event dispatch;
/// when a single-line text field is being edited (the field editor is first responder) and the click is not on a text control, first responder is returned to the window;
/// SwiftUI's focus loss follows, and the settings field saves through it. The event continues to dispatch unchanged, and buttons etc. respond as usual.
@MainActor
enum TextFieldBlankClickResigner {
    private static var monitor: Any?

    static func install() {
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .leftMouseDown) { event in
            MainActor.assumeIsolated { resignIfClickedOutside(event) }
            return event
        }
    }

    private static func resignIfClickedOutside(_ event: NSEvent) {
        guard let window = event.window,
              let editor = window.firstResponder as? NSTextView, editor.isFieldEditor,
              let contentView = window.contentView else { return }
        let point = contentView.convert(event.locationInWindow, from: nil)
        guard let hit = contentView.hitTest(point), !isTextInput(hit) else { return }
        window.makeFirstResponder(nil)
    }

    private static func isTextInput(_ view: NSView) -> Bool {
        var current: NSView? = view
        while let candidate = current {
            if candidate is NSText || candidate is NSTextField { return true }
            current = candidate.superview
        }
        return false
    }
}
