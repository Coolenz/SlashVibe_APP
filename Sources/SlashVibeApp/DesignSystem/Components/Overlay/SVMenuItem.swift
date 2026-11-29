import AppKit
import SwiftUI

/// The only dropdown / more / context menu in the main window (final "Dialogs and floating layers": floating layer corner radius 12, inner padding 6, 32 per row, body 13,
/// the selected item has a check, destructive items in red text; only dialogs dim, floating layers do not). It does not use the system `Menu` / `NSPopover` / `contextMenu`:
/// they have the system look and do not follow the day/night palette or the UI font size.
///
/// The menu is drawn at the window layer (`SVMenuHost` in `AppCanvas`), so it is not clipped by scroll areas or covered by later sibling views.
/// Clicking outside the layer or pressing Esc closes it; choosing an item closes the menu first, then executes.
struct SVMenuItem: Identifiable {
    enum Icon {
        case asset(String)
        case symbol(String)
        case view(AnyView)
    }

    let id = UUID()
    let title: String
    var icon: Icon? = nil
    var isSelected = false
    var isDestructive = false
    var isEnabled = true
    let action: () -> Void
}
