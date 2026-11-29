import SlashVibeDeviceProtocols
import SwiftUI

/// A single non-scrolling composition fits the current window without stretching.
enum OnboardingCanvasLayout {
    static let size = CGSize(width: 1280, height: 800)
    static func scale(in viewport: CGSize) -> CGFloat {
        min(viewport.width / size.width, viewport.height / size.height)
    }
}

/// Size the complete scene from its product bounds, then move and scale the held
/// endpoint into the existing teaching column.
enum OnboardingIntroLayout {
    static let alignmentDuration = 1.0
    static var sourceSize: CGSize { OnboardingMotionGeometry.sourceSize }
    // Size the product independently of typography and the 1280×800 content canvas.
    // The teaching endpoint and controller lessons retain their existing scale.
    static var productScale: CGFloat { Theme.Layout.night(1440) / sourceSize.width * 0.78 }
    static var videoSize: CGSize {
        CGSize(width: sourceSize.width * productScale, height: sourceSize.height * productScale)
    }
    // Center of the complete device in the common collection/split endpoint.
    static var deviceCenter: CGPoint {
        let bounds = OnboardingMotionGeometry.collectionBounds
        return CGPoint(x: bounds.midX, y: bounds.midY)
    }
    static var centeringOffset: CGSize {
        CGSize(width: (0.5 - deviceCenter.x / sourceSize.width) * videoSize.width,
               height: (0.5 - deviceCenter.y / sourceSize.height) * videoSize.height)
    }

    static func videoCenter(in size: CGSize, settled: Bool) -> CGPoint {
        let leftCenter = size.width >= 1200
            ? Theme.Layout.night(64) + (size.width - Theme.Layout.night(808)) / 2
            : size.width / 4
        return CGPoint(x: (settled ? leftCenter : size.width / 2) + centeringOffset.width,
                       y: size.height / 2 + centeringOffset.height)
    }

    /// Preserve the HTML scene's window/device ratio. The opening uses the same
    /// small product footprint; the completed scene moves into the teaching slot.
    static func playbackFrame(in size: CGSize, transfersAgents: Bool, settled: Bool) -> CGRect {
        let bounds = transfersAgents ? OnboardingMotionGeometry.agentTransferBounds : OnboardingMotionGeometry.collectionBounds
        let productWidth = (settled ? OnboardingMotionGeometry.collectionBounds.width : OnboardingMotionGeometry.agentTransferBounds.width) * productScale
        let scale = productWidth / bounds.width
        let target = videoCenter(in: size, settled: settled)
        let center = CGPoint(x: target.x - centeringOffset.width, y: target.y - centeringOffset.height)
        return CGRect(x: center.x - bounds.midX * scale, y: center.y - bounds.midY * scale,
                      width: sourceSize.width * scale, height: sourceSize.height * scale)
    }


}

// Open the product, play the approved three-terminal transfer, then move the
// shared endpoint left. Only the transfer's real end publishes the practice board.
struct OnboardingCollectionStage: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let size: CGSize
    let isFinished: Bool
    let reduceMotion: Bool
    let isActive: Bool
    let onFinished: () -> Void
    let onLeftAligned: () -> Void
    @State private var productOpened = false
    @State private var settled = false

    var body: some View {
        Group {
            let transfersAgents = productOpened || isFinished
            let surface = OnboardingIntroLayout.playbackFrame(in: size, transfersAgents: transfersAgents, settled: false)
            let frame = OnboardingIntroLayout.playbackFrame(in: size, transfersAgents: transfersAgents, settled: settled)
            OnboardingMotionView(resource: transfersAgents ? "agent-transfer" : "collection", paused: reduceMotion || !isActive,
                                 initialPosterResource: transfersAgents ? "agent-transfer-start" : "collection-start",
                                 centersCollectionPlayback: !transfersAgents,
                                 holdsCurrentFrameWhenPaused: true, loops: false, skipToEnd: reduceMotion, pinToEnd: isFinished,
                                 playbackEndTime: transfersAgents ? OnboardingMotionGeometry.agentCollapseDuration : nil,
                                 onFinished: {
                                     if transfersAgents { onFinished() }
                                     else { productOpened = true }
                                 })
                // Keep the decoding surface fixed while the camera moves.
                .frame(width: surface.width, height: surface.height)
                .scaleEffect(frame.width / surface.width)
                .position(x: frame.midX, y: frame.midY)
                .allowsHitTesting(false)
                .task(id: isFinished) {
                    guard isFinished else { settled = false; return }
                    if reduceMotion {
                        settled = true
                        onLeftAligned()
                        return
                    }
                    withAnimation(.easeInOut(duration: OnboardingIntroLayout.alignmentDuration)) {
                        settled = true
                    }
                    do { try await Task.sleep(for: .seconds(OnboardingIntroLayout.alignmentDuration)) }
                    catch { return }
                    guard !Task.isCancelled else { return }
                    onLeftAligned()
                }
        }.debugUIHotReloadable()
    }
}
