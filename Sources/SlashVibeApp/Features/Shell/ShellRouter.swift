import SlashVibeDomain
import SwiftUI

/// The dialog / overlay of which only one is open at a time in the main window (design mock "Dialogs and overlays": only one dialog open at a time).
/// The sidebar, Settings page, and plugin page only send open actions, and `AppShellView` draws them uniformly at the top layer of the window.
@MainActor
final class ShellRouter: ObservableObject {
    enum Overlay: Equatable {
        case accountMenu
        case contact
        case signOut
        case rerunGuide
    }

    @Published var overlay: Overlay?

    func present(_ overlay: Overlay) { self.overlay = overlay }
    func toggle(_ overlay: Overlay) { self.overlay = self.overlay == overlay ? nil : overlay }
    func dismiss() { overlay = nil }
}

private struct ShellRouterKey: EnvironmentKey {
    static let defaultValue: ShellRouter? = nil
}

extension EnvironmentValues {
    /// Takes only a reference and does not subscribe to changes: the shell only sends open / close actions in callbacks and does not redraw as a whole when an overlay toggles.
    /// Views that need to refresh with overlay state subscribe separately with `@ObservedObject`.
    var shellRouter: ShellRouter? {
        get { self[ShellRouterKey.self] }
        set { self[ShellRouterKey.self] = newValue }
    }
}
