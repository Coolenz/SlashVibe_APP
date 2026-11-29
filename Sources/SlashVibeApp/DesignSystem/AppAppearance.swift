import AppKit
import SwiftUI

/// Day/night appearance for the main window, menu-bar popover, and Agent Island is resolved uniformly from here. Day colors come from the main-window design spec Page v2;
/// Agent Island has no separate day design, so it takes tokens from the main window's day-mode counterparts (overlay, card, text, button).
/// The other floating `NSPanel`s (recording capsule, etc.) have only a night design and always use `lockedOverlayAppearance`.
@MainActor
enum AppAppearance {
    static let preferenceKey = AppPreferenceKeys.Appearance.selection
    static let supportsLight = true
    private static var currentSelection = Selection.dark.rawValue

    enum Selection: String, CaseIterable {
        case dark, light
    }

    static func effectiveScheme(for rawValue: String) -> ColorScheme {
        if supportsLight, Selection(rawValue: rawValue) == .light { return .light }
        return .dark
    }

    static func nativeAppearance(for selection: String? = nil) -> NSAppearance? {
        NSAppearance(named: effectiveScheme(for: selection ?? currentSelection) == .dark ? .darkAqua : .aqua)
    }

    static let lockedOverlayAppearance = NSAppearance(named: .darkAqua)

    static func apply(_ selection: String) {
        currentSelection = selection
        let appearance = nativeAppearance()
        NSApp.windows.forEach { window in
            let followsApp = (window as? AppAppearanceFollowingPanel)?.followsAppAppearance == true
            guard followsApp || !(window is NSPanel) else { return }
            window.appearance = appearance
            window.contentView?.appearance = appearance
        }
    }
}

/// Floating panels declared to follow the App's day/night (set by the `.followsApp` setting of `SwiftUIFloatingPanelHost`).
/// Other `NSPanel`s keep their own appearance, and `AppAppearance.apply` does not touch them.
@MainActor
protocol AppAppearanceFollowingPanel: NSPanel {
    var followsAppAppearance: Bool { get }
}
