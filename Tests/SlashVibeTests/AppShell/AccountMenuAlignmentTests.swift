import AppKit
import SwiftUI
import Testing
@testable import SlashVibeApp

@MainActor
@Suite("AccountMenuAlignment")
struct AccountMenuAlignmentTests {
    private static let canvas = CGSize(width: 600, height: 400)

    @Test("The avatar in the avatar menu header aligns with the left edge of the avatar in the sidebar account row",
          .bug(id: "swiftui-frame-overflow-shifts-layout", "When the menu content is wider than its fixed width it overflows centered, shifting the header left"))
    func accountMenuHeaderOverlaysSidebarRow() throws {
        let row = try render(sidebarRow)
        let router = ShellRouter()
        router.present(.accountMenu)
        let menu = try render(
            ShellOverlayLayer(router: router, accountName: "SlashVibe", accountEmail: "someone@example.com",
                              onSettings: {}, onHelp: {}, onUpdate: { _ in })
        )
        let rowLogo = try #require(leftmostLogoGreen(in: row))
        let menuLogo = try #require(leftmostLogoGreen(in: menu))
        #expect(abs(rowLogo.x - menuLogo.x) <= 1)
        #expect(abs(rowLogo.y - menuLogo.y) <= 1)
    }

    private var sidebarRow: some View {
        // Matches the position of the account row in `Sidebar`: sidebar left/right xxl, top night(48), the account row is inset a further xs on the left.
        SidebarAccountRow(name: "SlashVibe", isOpen: true, onOpen: {})
            .padding(.leading, Theme.Spacing.xs)
            .padding(.horizontal, Theme.Spacing.xxl)
            .padding(.top, Theme.Layout.night(48))
            .frame(width: Theme.Layout.sidebarWidth)
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func render(_ view: some View) throws -> NSBitmapImageRep {
        let host = NSHostingView(rootView: view
            .frame(width: Self.canvas.width, height: Self.canvas.height)
            .background(Color.black)
            .environment(\.colorScheme, .dark))
        host.frame = NSRect(origin: .zero, size: Self.canvas)
        host.layoutSubtreeIfNeeded()
        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        return image
    }

    /// Within the account row height range, the pixel position (converted to pt) of the leftmost column of the LogoMark green slash.
    private func leftmostLogoGreen(in image: NSBitmapImageRep) -> CGPoint? {
        let scale = CGFloat(image.pixelsWide) / Self.canvas.width
        let band = Int(Theme.Layout.night(48 + 27) * scale)
        for x in 0..<image.pixelsWide {
            for y in 0..<min(band, image.pixelsHigh) {
                guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                if color.greenComponent > 0.6, color.redComponent < 0.5, color.blueComponent < 0.5 {
                    return CGPoint(x: CGFloat(x) / scale, y: CGFloat(y) / scale)
                }
            }
        }
        return nil
    }
}
