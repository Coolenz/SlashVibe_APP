import SlashVibeDomain
import SwiftUI

/// Device screen simulation frame: the session list ordering preview in Settings › Device and the device screen preview in plugin management share the same outer frame —
/// square corners, black background, 1px divider-colored stroke, proportional to the device screen's logical canvas, drawing only what the screen shows, not the body or keys (NextDevice final).
/// The content fills the frame itself: the firmware rendering view draws at its own size, and the preview image and the frame are both in the proportion of the device screen's logical canvas.
struct DeviceScreenFrame<Content: View>: View {
    /// The device screen's logical canvas (landscape): the proportion is taken only from `DevicePluginDisplayParameters.current`, and no number is recorded separately here.
    static var logicalSize: CGSize {
        let display = DevicePluginDisplayParameters.current
        return CGSize(width: display.logicalWidth, height: display.logicalHeight)
    }

    @ViewBuilder let content: Content

    var body: some View {
        GeometryReader { proxy in
            ZStack(alignment: .topLeading) {
                Color.black
                content.frame(width: proxy.size.width, height: proxy.size.height)
            }
            .clipped()
        }
        .aspectRatio(Self.logicalSize.width / Self.logicalSize.height, contentMode: .fit)
        .overlay(Rectangle().stroke(Theme.Colors.divider, lineWidth: 1))
        .environment(\.colorScheme, .dark)
    }
}
