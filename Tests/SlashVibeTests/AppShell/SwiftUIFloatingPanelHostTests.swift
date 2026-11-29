import AppKit
import SlashVibeDeviceProtocols
import SwiftUI
import Testing
@testable import SlashVibeApp

@Suite("SwiftUIFloatingPanelHost")
struct SwiftUIFloatingPanelHostTests {
    @Test
    @MainActor
    func preferredContentSizeDrivesPanelGeometryWhenVisible() {
        let host = SwiftUIFloatingPanelHost(
            rootView: Color.clear.frame(width: 180, height: 44),
            contentRect: NSRect(x: 0, y: 0, width: 10, height: 10)
        )

        host.prepareForDisplay()

        let panelSize = host.panel.contentView?.frame.size ?? .zero
        #expect(panelSize.width == 180)
        #expect(panelSize.height == 44)
        #expect(host.panel.appearance?.name == .darkAqua)
    }
}
