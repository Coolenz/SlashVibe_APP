import AppKit
import SwiftUI
import Testing
@testable import SlashVibeApp

@MainActor
@Suite("PluginDetailBody")
struct PluginDetailBodyTests {
    /// The marker color filling the preview: outer frame black background, content black background, so what is measured is the visible extent of the device screen's outer frame.
    private static let marker = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)

    @Test("When detail content is scrolled to the bottom, the device screen preview is still fully shown and keeps the device screen aspect ratio",
          .bug(id: "plugin-preview-cropped-by-detail-scroll", "The preview is inside the scroll area; after the content scrolls its top is cropped and it looks flatter than the device screen"),
          arguments: [CGSize(width: 460, height: 600), CGSize(width: 460, height: 300)])
    func previewStaysWholeAtDeviceAspect(canvas: CGSize) throws {
        let host = NSHostingView(rootView: PluginDetailBody {
            DeviceScreenFrame { Color(nsColor: Self.marker) }
        } content: {
            VStack(spacing: 0) {
                ForEach(0..<40, id: \.self) { _ in Color.black.frame(height: 40) }
            }
        }
        .frame(width: canvas.width, height: canvas.height, alignment: .top)
        .background(Color.black))
        host.frame = NSRect(origin: .zero, size: canvas)
        let window = NSWindow(contentRect: host.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = host
        host.layoutSubtreeIfNeeded()

        let scroll = try #require(Self.scrollView(in: host))
        let document = try #require(scroll.documentView)
        let overflow = document.frame.height - scroll.contentView.bounds.height
        #expect(overflow > 0)
        scroll.contentView.scroll(to: NSPoint(x: 0, y: document.isFlipped ? overflow : 0))
        scroll.reflectScrolledClipView(scroll.contentView)
        host.layoutSubtreeIfNeeded()

        let image = try #require(host.bitmapImageRepForCachingDisplay(in: host.bounds))
        host.cacheDisplay(in: host.bounds, to: image)
        let visible = try #require(markerBounds(in: image, canvas: canvas))

        let logical = DeviceScreenFrame<EmptyView>.logicalSize
        let aspect = logical.width / logical.height
        #expect(abs(visible.width / visible.height - aspect) < 0.03)
        #expect(visible.minY <= 1.5)
        // If it fits it fills the panel width; if not, it yields the scroll area's minimum height, scaling down proportionally and centered.
        let roomForPreview = canvas.height - Theme.Spacing.lg - PluginDetailBody<EmptyView, EmptyView>.scrollMinHeight
        #expect(abs(visible.width - min(canvas.width, roomForPreview * aspect)) <= 3)
        #expect(abs(visible.midX - canvas.width / 2) <= 1.5)
    }

    private static func scrollView(in view: NSView) -> NSScrollView? {
        if let scroll = view as? NSScrollView { return scroll }
        for subview in view.subviews {
            if let scroll = scrollView(in: subview) { return scroll }
        }
        return nil
    }

    /// Visible extent of the marker color (pt, origin at top left): the preview is horizontally centered; first measure the top/bottom edges along the canvas midline, then the left/right edges along its half height.
    private func markerBounds(in image: NSBitmapImageRep, canvas: CGSize) -> CGRect? {
        let scale = CGFloat(image.pixelsWide) / canvas.width
        func isMarker(_ x: Int, _ y: Int) -> Bool {
            guard let color = image.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { return false }
            return color.redComponent > 0.8 && color.greenComponent < 0.5 && color.blueComponent > 0.8
        }
        let rows = (0..<image.pixelsHigh).filter { isMarker(image.pixelsWide / 2, $0) }
        guard let top = rows.first, let bottom = rows.last else { return nil }
        let columns = (0..<image.pixelsWide).filter { isMarker($0, (top + bottom) / 2) }
        guard let left = columns.first, let right = columns.last else { return nil }
        return CGRect(x: CGFloat(left) / scale, y: CGFloat(top) / scale,
                      width: CGFloat(right - left + 1) / scale, height: CGFloat(bottom - top + 1) / scale)
    }
}
