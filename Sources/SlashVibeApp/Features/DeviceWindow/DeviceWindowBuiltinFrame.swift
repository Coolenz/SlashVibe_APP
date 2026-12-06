import AppKit

/// The most recent picture of the built-in source, kept by the simulated device window. The firmware rendering library hands out a frame only when something was redrawn; when nothing was, `nm_screen_frame` returns nothing (`Scripts/firmware-screen/bridge.m`), and the screen view shows the picture kept here. The screen view is rebuilt on every display-source switch, so the picture lives with the window, not with the view. On the device this role belongs to the panel: the picture stays in its framebuffer, which the hardware keeps scanning.
@MainActor
final class DeviceWindowBuiltinFrame {
    private var image: CGImage?

    /// Keeps a picture that was just shown.
    func keep(_ image: CGImage) {
        self.image = image
    }

    /// Drops the kept picture. Called when the simulated device window closes and hands the rendering library back to the Settings preview: from then on the library draws the preview's board, which the kept picture no longer shows.
    func discard() {
        image = nil
    }

    /// The picture a screen view shows when it joins the window. With a kept picture it takes one frame first (`takeFrame`), and this must happen before the first draw: a frame taken only when the timer fires shows a board change made while the plugin was on screen one frame late. No frame returned means nothing changed, so the kept picture is current. Without a kept picture nothing is taken: when the window is first shown the screen view joins the window before the mirror session starts (`DeviceWindowPanel.present`), and the frame taken would belong to another board in the library.
    func imageOnAppear(takeFrame: () -> CGImage?) -> CGImage? {
        guard let kept = image else { return nil }
        guard let next = takeFrame() else { return kept }
        image = next
        return next
    }
}
