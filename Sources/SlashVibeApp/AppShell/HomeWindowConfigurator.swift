import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

/// Applies AppKit window chrome that SwiftUI Window Scene modifiers do not cover.
///
/// The home window does not remember its geometry: every time it opens it takes the
/// default size, centered on screen.
struct HomeWindowConfigurator: NSViewRepresentable {
    func makeNSView(context: Context) -> NSView {
        HomeWindowChromeView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        (nsView as? HomeWindowChromeView)?.configureIfNeeded()
    }
}


private final class HomeWindowChromeView: NSView {
    private var didConfigure = false

    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        configureIfNeeded()
    }

    func configureIfNeeded() {
        guard let window, !didConfigure else { return }
        didConfigure = true

        window.title = Bundle.main.object(forInfoDictionaryKey: "CFBundleDisplayName") as! String
        window.titlebarAppearsTransparent = true
        window.titleVisibility = .hidden
        window.isMovableByWindowBackground = false
        window.backgroundColor = .clear
        window.contentView?.appearance = AppAppearance.nativeAppearance()

        Self.applyDefaultFrame(to: window, display: false)
        // SwiftUI's scene restoration can overwrite the first frame later in the
        // same run loop; reapply the default once after it.
        DispatchQueue.main.async { [weak window] in
            guard let window else { return }
            Self.applyDefaultFrame(to: window, display: true)
        }

        // Bring the home window to the front on open. SwiftUI `openWindow` creates the
        // window but under `.accessory` activation policy it may not become key/frontmost
        // on its own; `ActivationPolicyController` flips to `.regular` on `didBecomeKey`.
        NSApp.activate(ignoringOtherApps: true)
        window.makeKeyAndOrderFront(nil)
    }

    private static func applyDefaultFrame(to window: NSWindow, display: Bool) {
        var frame = window.frame
        frame.size = NSSize(width: Theme.Layout.defaultWindowWidth, height: Theme.Layout.defaultWindowHeight)
        window.setFrame(frame, display: display)
        window.center()
    }
}
