import SwiftUI

/// Start splitting at the first thumbnail and expand during movie playback.
/// Playback time drives the transform, so decoding or scene pauses cannot race it.
struct OnboardingSplitStage: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let size: CGSize
    let reduceMotion: Bool
    let isActive: Bool
    let fromProductRect: CGRect
    let onFinished: () -> Void

    var body: some View {
        Group {
            let target = OnboardingPosturesLayout.videoRect(for: OnboardingPosturesLayout.introRect(in: size))
            let origin = OnboardingPosturesLayout.videoRect(for: fromProductRect)
            OnboardingMotionView(resource: "split", paused: reduceMotion || !isActive,
                initialPosterResource: "collection", holdsCurrentFrameWhenPaused: true,
                splitFraming: OnboardingSplitFraming(origin: origin, target: target, viewport: size),
                loops: false, skipToEnd: reduceMotion,
                revealAfter: OnboardingSplitFraming.teachingRevealTime, onReveal: onFinished)
                .frame(width: size.width, height: size.height)
                .allowsHitTesting(false)
                .transaction { $0.animation = nil }
        }.debugUIHotReloadable()
    }
}
