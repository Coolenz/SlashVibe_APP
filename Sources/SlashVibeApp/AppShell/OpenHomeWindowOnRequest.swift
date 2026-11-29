import AppKit
import SwiftUI

extension Notification.Name {
    static let openSlashVibeHomeWindow = Notification.Name("openSlashVibeHomeWindow")
}

struct OpenHomeWindowOnRequest: ViewModifier {
    @Environment(\.openWindow) private var openWindow

    func body(content: Content) -> some View {
        content
            .onReceive(NotificationCenter.default.publisher(for: .openSlashVibeHomeWindow)) { _ in
                openWindow(id: AppWindowID.home)
            }
    }
}

extension View {
    func openHomeWindowOnRequest() -> some View {
        modifier(OpenHomeWindowOnRequest())
    }
}
