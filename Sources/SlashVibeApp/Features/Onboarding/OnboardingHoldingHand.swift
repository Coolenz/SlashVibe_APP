import AppKit
import SwiftUI

/// CC0 grip illustration. No hand contours are drawn in SwiftUI.
struct OnboardingHoldingHand: View {
    let front: Bool
    static let enlargement: CGFloat = 1.25

    private static let foreground = resource("front")
    private static let background = resource("back")

    var body: some View {
        GeometryReader { geometry in
            // The source phone occupied (80, 2, 145, 289). Replace that region
            // with the controller without altering the original hand contour.
            let sx = geometry.size.width / 145
            let sy = geometry.size.height / 289
            Image(nsImage: front ? Self.foreground : Self.background)
                .resizable()
                .frame(width: 350 * sx, height: 365 * sy)
                // Enlarge both layers around the thumb height to retain joystick alignment.
                .scaleEffect(Self.enlargement, anchor: UnitPoint(x: 0.5, y: 125.0 / 365.0))
                .position(x: (135 - 80) * sx, y: (162.5 - 2 - 35) * sy)
        }
        .allowsHitTesting(false)
    }

    private static func resource(_ layer: String) -> NSImage {
        guard let url = Bundle.main.url(forResource: "OnboardingHoldingHand-" + layer, withExtension: "png"),
              let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing licensed onboarding hand resource: \(layer)")
        }
        return image
    }
}
