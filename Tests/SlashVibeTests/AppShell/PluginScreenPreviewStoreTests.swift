import AppKit
import SlashVibeApplication
import SlashVibeDomain
import Testing
@testable import SlashVibeApp

/// Device screen preview in plugin management: shows the same frame the on-screen service hands to the device link, with the same orientation as on the device --
/// the physical frame (480×800, the logical image rotated 90° counterclockwise) is rotated back to logical landscape in the preview.
@Suite
@MainActor
struct PluginScreenPreviewStoreTests {
    @Test
    func previewShowsTheForwardedFrameInLogicalOrientation() throws {
        // The top-left corner of the physical frame is painted red: by the renderer's rotation convention (`AppKitDevicePluginViewRenderer`), it corresponds to the top-right corner of the logical image.
        let physical = try #require(CGContext(
            data: nil, width: 480, height: 800, bitsPerComponent: 8, bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        physical.setFillColor(CGColor(red: 0, green: 0, blue: 0, alpha: 1))
        physical.fill(CGRect(x: 0, y: 0, width: 480, height: 800))
        physical.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        physical.fill(CGRect(x: 0, y: 740, width: 60, height: 60))
        let physicalImage = try #require(physical.makeImage())
        let jpeg = try #require(
            NSBitmapImageRep(cgImage: physicalImage).representation(using: .jpeg, properties: [:]))

        let store = PluginScreenPreviewStore()
        store.beginViewing()
        store.offer(DevicePluginPreviewFrame(pluginID: "p.alpha", jpeg: jpeg, parameters: .current))

        let preview = try #require(store.image(for: "p.alpha"))
        #expect(preview.size == NSSize(width: 800, height: 480))
        #expect(Self.isRed(Self.color(preview, x: 770, yFromBottom: 450)))
        #expect(!Self.isRed(Self.color(preview, x: 30, yFromBottom: 450)))
    }

    /// Gets the color of a point on the preview image. The bitmap context y axis points up, with coordinates starting from the bottom left.
    private static func color(_ image: NSImage, x: Int, yFromBottom: Int) -> (Int, Int, Int) {
        let cgImage = image.cgImage(forProposedRect: nil, context: nil, hints: nil)!
        let context = CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)!
        context.draw(
            cgImage,
            in: CGRect(x: -CGFloat(x), y: -CGFloat(yFromBottom), width: CGFloat(cgImage.width), height: CGFloat(cgImage.height)))
        let pixel = context.data!.assumingMemoryBound(to: UInt8.self)
        return (Int(pixel[0]), Int(pixel[1]), Int(pixel[2]))
    }

    private static func isRed(_ color: (Int, Int, Int)) -> Bool {
        color.0 > 200 && color.1 < 80 && color.2 < 80
    }
}
