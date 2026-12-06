import AppKit
import Testing
@testable import SlashVibeApp

/// The built-in screen's view is rebuilt on every display-source switch; the first picture it shows must be the current one.
@MainActor
@Suite
struct DeviceWindowBuiltinFrameTests {
    @Test(.bug(id: "docs/pitfalls/simulator-builtin-screen-blank-after-source-switch.md",
               "Switching to a plugin and back leaves the built-in screen blank while the rendering library has nothing new to draw"))
    func rebuiltScreenShowsKeptPictureWhenLibraryHasNothingNew() throws {
        let frame = DeviceWindowBuiltinFrame()
        let shownBeforeSwitch = try Self.picture()
        frame.keep(shownBeforeSwitch)

        #expect(frame.imageOnAppear(takeFrame: { nil }) === shownBeforeSwitch)
    }

    @Test
    func rebuiltScreenShowsChangeMadeWhilePluginWasOnScreen() throws {
        let frame = DeviceWindowBuiltinFrame()
        let shownBeforeSwitch = try Self.picture()
        let drawnWhilePluginWasOnScreen = try Self.picture()
        frame.keep(shownBeforeSwitch)

        // Taken before the first draw, and kept for the next rebuilt screen.
        #expect(frame.imageOnAppear(takeFrame: { drawnWhilePluginWasOnScreen }) === drawnWhilePluginWasOnScreen)
        #expect(frame.imageOnAppear(takeFrame: { nil }) === drawnWhilePluginWasOnScreen)
    }

    @Test
    func pictureKeptBeforeDiscardIsNotShownAfterDiscard() throws {
        let frame = DeviceWindowBuiltinFrame()
        let shownBeforeRelease = try Self.picture()
        frame.keep(shownBeforeRelease)
        frame.discard()

        #expect(frame.imageOnAppear(takeFrame: { shownBeforeRelease }) == nil)
    }

    private static func picture() throws -> CGImage {
        let context = try #require(CGContext(
            data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
            space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue))
        context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.makeImage())
    }
}
