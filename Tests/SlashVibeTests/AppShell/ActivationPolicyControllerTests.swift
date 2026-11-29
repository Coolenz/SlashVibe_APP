import AppKit
import SlashVibeDeviceProtocols
import Testing
@testable import SlashVibeApp

@Suite("ActivationPolicyController")
@MainActor
struct ActivationPolicyControllerTests {

    @Test
    func hasVisibleMainWindowRequiresVisibleMainCapableWindow() {
        let hiddenWindow = MockMainWindow(canBecomeMain: true, isVisible: false)

        let hasMainWindow = ActivationPolicyController.hasVisibleMainWindow(
            in: [hiddenWindow],
            excluding: nil
        )

        #expect(!hasMainWindow)
    }
}

@MainActor
final class MockMainWindow: NSWindow {
    private let mainCapable: Bool
    private let mockVisible: Bool

    init(canBecomeMain: Bool, isVisible: Bool) {
        self.mainCapable = canBecomeMain
        self.mockVisible = isVisible
        super.init(
            contentRect: NSRect(x: 0, y: 0, width: 320, height: 240),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
    }

    override var canBecomeMain: Bool { mainCapable }

    override var isVisible: Bool { mockVisible }
}
