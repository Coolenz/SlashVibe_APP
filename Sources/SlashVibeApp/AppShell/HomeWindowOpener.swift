import AppKit
import SlashVibeDeviceProtocols
import SwiftUI

/// Opens the home Window Scene from AppDelegate or other non-View contexts.
enum HomeWindowOpener {
    @MainActor
    static func requestOpen() {
        NSApp.activate(ignoringOtherApps: true)
        NotificationCenter.default.post(name: .openSlashVibeHomeWindow, object: nil)
    }

    /// Used when a browser sign-in has a result: the browser was just opened and still holds the foreground, so bringing the app forward this time would be taken back by it,
    /// so bring it forward once more after a short while if it is still not in the foreground.
    @MainActor
    static func requestOpenAfterBrowser() {
        requestOpen()
        Task { @MainActor in
            try? await Task.sleep(for: browserSettleDelay)
            if !NSApp.isActive { requestOpen() }
        }
    }

    /// Time needed for the browser to take the foreground after opening a link (measured about 0.3 s on Chrome), with headroom.
    static let browserSettleDelay: Duration = .seconds(1)
}
