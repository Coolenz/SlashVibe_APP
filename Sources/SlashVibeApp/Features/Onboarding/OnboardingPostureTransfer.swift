import SlashVibeDeviceProtocols
import SwiftUI

struct OnboardingPostureAnchor: PreferenceKey {
    static var defaultValue: Anchor<CGRect>? { nil }
    static func reduce(value: inout Anchor<CGRect>?, nextValue: () -> Anchor<CGRect>?) {
        if let next = nextValue() { value = next }
    }
}

enum OnboardingPosturesLayout {
    static let screenThumbnailScale: CGFloat = 0.85
    static let splitExpansionDuration: TimeInterval = 0.55

    static func splitExpansionProgress(at seconds: TimeInterval) -> CGFloat {
        let t = CGFloat(min(1, max(0, seconds / splitExpansionDuration)))
        return t * t * (3 - 2 * t)
    }

    /// Project the entire movie from its visible opened-product rectangle.
    static func videoRect(for product: CGRect) -> CGRect {
        let bounds = OnboardingMotionGeometry.collectionBounds
        let scale = product.width / bounds.width
        return CGRect(x: product.minX - bounds.minX * scale,
                      y: product.minY - bounds.minY * scale,
                      width: OnboardingMotionGeometry.sourceSize.width * scale,
                      height: OnboardingMotionGeometry.sourceSize.height * scale)
    }

    static func productRect(in slot: CGRect) -> CGRect {
        let source = OnboardingMotionGeometry.collectionBounds.size
        let scale = min(slot.width / source.width, slot.height / source.height) * screenThumbnailScale
        let size = CGSize(width: source.width * scale, height: source.height * scale)
        return CGRect(x: slot.midX - size.width / 2, y: slot.midY - size.height / 2,
                      width: size.width, height: size.height)
    }

    static func introRect(in viewport: CGSize) -> CGRect {
        let bounds = OnboardingMotionGeometry.collectionBounds
        let scale = OnboardingIntroLayout.productScale
        let center = OnboardingIntroLayout.videoCenter(in: viewport, settled: true)
        let video = OnboardingIntroLayout.videoSize
        return CGRect(x: center.x - video.width / 2 + bounds.minX * scale,
                      y: center.y - video.height / 2 + bounds.minY * scale,
                      width: bounds.width * scale, height: bounds.height * scale)
    }
}

/// The same opened-product poster moves between the previous scene and column 1.
/// Entry into the three-column scene; departure plays the split movie directly.
struct OnboardingPostureTransfer: View {
    let from: CGRect
    let to: CGRect
    let reduceMotion: Bool
    let onFinished: () -> Void
    @State private var arrived = false

    var body: some View {
        let rect = arrived ? to : from
        let fadesScreen = arrived ? to.width < from.width : from.width < to.width
        Image(nsImage: OnboardingPostureStill.screen).resizable()
            // Animate a transform on one image instead of relaying it out every frame.
            // Resizing the image itself can crossfade cached SwiftUI renderings.
            .frame(width: from.width, height: from.height)
            .mask { OnboardingScreenFadeMask(strength: fadesScreen ? 1 : 0) }
            .scaleEffect(x: rect.width / from.width, y: rect.height / from.height)
            .position(x: rect.midX, y: rect.midY)
            .task {
                do {
                    // Commit the starting geometry before animating it.
                    try await Task.sleep(for: .milliseconds(20))
                    withAnimation(reduceMotion ? nil : .easeInOut(duration: 0.55)) { arrived = true }
                    if !reduceMotion { try await Task.sleep(for: .milliseconds(550)) }
                } catch { return }
                guard !Task.isCancelled else { return }
                onFinished()
            }
    }
}
