import SlashVibeDeviceProtocols
import SwiftUI
import SlashVibeApplication

/// Layout anchors describe presentation only; device/tutorial truth stays in its coordinator.
struct OnboardingLayoutAnchors {
    var controller: Anchor<CGRect>?
    var viewport: Anchor<CGRect>?
}

struct OnboardingControllerAnchor: PreferenceKey {
    static var defaultValue: OnboardingLayoutAnchors { OnboardingLayoutAnchors() }
    static func reduce(value: inout OnboardingLayoutAnchors, nextValue: () -> OnboardingLayoutAnchors) {
        let next = nextValue()
        if let controller = next.controller { value.controller = controller }
        if let viewport = next.viewport { value.viewport = viewport }
    }
}

enum OnboardingControllerLayout {
    // Actual visible controller bounds in the supplied split endpoint (1280 × 800).
    static var endpointBounds: CGRect { OnboardingMotionGeometry.controllerBounds }
    static var displaySize: CGSize {
        CGSize(width: endpointBounds.width * OnboardingIntroLayout.productScale,
               height: endpointBounds.height * OnboardingIntroLayout.productScale)
    }

    static func splitEndpoint(in viewport: CGSize) -> CGRect {
        let center = OnboardingIntroLayout.videoCenter(in: viewport, settled: true)
        let video = OnboardingIntroLayout.videoSize
        let scale = video.width / OnboardingIntroLayout.sourceSize.width
        return CGRect(x: center.x - video.width / 2 + endpointBounds.minX * scale,
                      y: center.y - video.height / 2 + endpointBounds.minY * scale,
                      width: endpointBounds.width * scale, height: endpointBounds.height * scale)
    }
}

/// The split movie and all controller lessons share one projected frame. Only
/// pixels switch after decoding; content layout never relocates or resizes the device.
struct OnboardingControllerTransition: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let viewport: CGSize
    let entersFromSplit: Bool
    let reduceMotion: Bool
    let step: DeviceTutorialCoordinator.Step
    let pageName: String
    let focus: Int
    let lastListFocus: Int
    let displayedMotion: String?
    var loopsMotion = true
    var onMotionFinished: ((String) -> Void)? = nil
    @State private var showingEndpoint = true

    private static let endpoint: NSImage = {
        guard let url = Bundle.main.url(forResource: "OnboardingMotion-split", withExtension: "jpg"),
              let image = NSImage(contentsOf: url) else {
            preconditionFailure("Missing split endpoint frame")
        }
        return image
    }()

    var body: some View {
        Group {
            let rect = OnboardingControllerLayout.splitEndpoint(in: viewport)
            ZStack {
                if showingEndpoint && entersFromSplit {
                    endpointImage(size: rect.size)
                        .transition(.identity)
                }
                OnboardingControllerArtwork(step: step, pageName: pageName, focus: focus,
                    lastListFocus: lastListFocus, displayedMotion: displayedMotion,
                    loopsMotion: loopsMotion,
                    onMotionFinished: onMotionFinished,
                    onReady: {
                        guard entersFromSplit, showingEndpoint else { return }
                        showingEndpoint = false
                    })
                    .frame(width: OnboardingControllerLayout.displaySize.width, height: OnboardingControllerLayout.displaySize.height)
                    .opacity(showingEndpoint && entersFromSplit ? 0 : 1)
            }
            .frame(width: rect.width, height: rect.height)
            .position(x: rect.midX, y: rect.midY)
            .transaction { $0.animation = nil }
            .task(id: entersFromSplit) {
                showingEndpoint = entersFromSplit
            }
        }.debugUIHotReloadable()
    }

    private func endpointImage(size: CGSize) -> some View {
        let crop = OnboardingControllerLayout.endpointBounds
        let source = OnboardingIntroLayout.sourceSize
        let scale = min(size.width / crop.width, size.height / crop.height)
        return Image(nsImage: Self.endpoint).resizable()
            .frame(width: source.width * scale, height: source.height * scale)
            .offset(x: -crop.minX * scale, y: -crop.minY * scale)
            .frame(width: crop.width * scale, height: crop.height * scale, alignment: .topLeading)
            .clipped()
            .frame(width: size.width, height: size.height)
            .overlay { OnboardingEndpointSwitchTint(crop: crop) }
    }
}
