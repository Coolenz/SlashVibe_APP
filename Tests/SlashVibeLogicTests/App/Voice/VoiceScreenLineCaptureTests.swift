import CoreGraphics
import Foundation
import SlashVibeDomain
import Testing
@testable import SlashVibeInfrastructure

/// Pure-function part of frozen-window visual line capture: OCR recognition language mapping (scene-routing.md "Window freezing and OCR")
/// and OCR sub-line rect → AX global coordinate conversion (scene-routing.md "Cross-source dedup" coordinate unification).
/// For tests of the block assembly funnel see HostScreenLineBlockAssemblyTests.
@Suite
struct VisionScreenLineCaptureTests {
    /// Pixel domain → AX global domain: window origin translation + measured scale (2x Retina, window not at the main screen origin).
    /// This is the precondition for cross-source spatial dedup to be decidable — spatial rules fed two coordinate systems either never hit,
    /// or wrongly delete OCR-only lines.
    @Test
    func lineRectsMapFromPixelDomainToGlobalScreenCoordinates() {
        // The window sits at global (300, 200), 1200×800 points; the screenshot is 2400×1600 pixels (2x).
        let rects = VisionHostScreenLineCaptureAdapter.globalLineRects(
            outputs: [
                HostScreenLineAssemblyOutput(text: "Body line", lineRects: [
                    CGRect(x: 100, y: 40, width: 400, height: 32),
                ]),
                HostScreenLineAssemblyOutput(text: "Two lines in block", lineRects: [
                    CGRect(x: 200, y: 80, width: 100, height: 30),
                    CGRect(x: 200, y: 120, width: 100, height: 30),
                ]),
            ],
            windowFrame: CGRect(x: 300, y: 200, width: 1200, height: 800),
            imageSize: CGSize(width: 2400, height: 1600)
        )
        #expect(rects == [[HostScreenRect(x: 350, y: 220, width: 200, height: 16)], [
            HostScreenRect(x: 400, y: 240, width: 50, height: 15),
            HostScreenRect(x: 400, y: 260, width: 50, height: 15),
        ]])
    }

}
