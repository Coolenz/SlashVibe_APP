import SlashVibeDeviceProtocols
import SwiftUI
import SlashVibeApplication

/// Supplied controller motion, with static artwork for non-interactive scenes.
struct OnboardingControllerArtwork: View {
    @ObserveDebugUIHotReload private var uiHotReload
    @Environment(\.locale) private var interfaceLocale
    let step: DeviceTutorialCoordinator.Step
    var pageName = ""
    var focus = 0
    var lastListFocus = 0
    var displayedMotion: String? = nil
    var loopsMotion = true
    var onMotionFinished: ((String) -> Void)? = nil
    var onReady: (() -> Void)? = nil
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    // Own the reference without subscribing here; only the highlight observes it.
    @State private var playback = OnboardingPlaybackClock()

    private var motion: String? {
        // Informational states never demonstrate a held/pressed key.
        if step == .collection || step == .statuses { return nil }
        if step == .split { return "button2" }
        if step == .voice { return displayedMotion }
        return displayedMotion ?? DeviceTutorialCoordinator.guidanceMotion(
            step: step,
            pageName: pageName,
            focus: focus,
            lastListFocus: lastListFocus
        )
    }

    var body: some View {
        Group {
            let _ = interfaceLocale
            Group {
                if let motion {
                    OnboardingMotionView(resource: motion, paused: reduceMotion || scenePhase != .active,
                        crop: OnboardingMotionGeometry.controllerBounds,
                        loops: loopsMotion,
                        onFinished: { onMotionFinished?(motion) },
                        onReady: onReady,
                        onPlaybackTime: { resource, seconds in
                            playback.update(resource: resource, seconds: seconds)
                        })
                        .frame(width: OnboardingControllerLayout.displaySize.width, height: OnboardingControllerLayout.displaySize.height)
                        .allowsHitTesting(false)
                } else {
                    staticArtwork
                }
            }
            .overlay {
                OnboardingControlHighlight(pose: .controller, crop: OnboardingMotionGeometry.controllerBounds, motion: motion,
                    playback: playback, holdsHighlight: reduceMotion || scenePhase != .active)
            }
            .overlay {
                if step == .statuses {
                    OnboardingButtonBadges(crop: OnboardingMotionGeometry.controllerBounds)
                }
            }
        }.debugUIHotReloadable()
    }

    private var staticArtwork: some View {
        OnboardingMotionView(resource: "button1", paused: true, crop: OnboardingMotionGeometry.controllerBounds, loops: false, pinToEnd: true, onReady: onReady)
            .frame(width: OnboardingControllerLayout.displaySize.width, height: OnboardingControllerLayout.displaySize.height)
            .allowsHitTesting(false)
    }
}
