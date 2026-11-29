import AppKit
import SwiftUI

/// Posture illustrations only. This is neither a mode picker nor a required
/// sequence of physical actions; the tutorial keeps its existing confirmation.
struct OnboardingUsagePosturesView: View {
    @ObserveDebugUIHotReload private var uiHotReload

    static var directionHeading: Text {
        var title = AttributedString(CreatorCopy.directionTitle)
        guard let subject = title.range(of: CreatorCopy.directionSubject) else {
            preconditionFailure("Onboarding direction title must contain its localized subject")
        }
        title[subject].foregroundColor = Theme.Colors.logoAccent
        return Text(title)
    }

    var hidesFirstProduct = false

    var body: some View {
        VStack(spacing: Theme.Layout.night(16)) {
            HStack(alignment: .top, spacing: Theme.Layout.night(32)) {
                posture(.attached, title: CreatorCopy.postureAttachedScreen)
                posture(.expanded, title: CreatorCopy.postureExpandedScreen)
                posture(.handheld, title: CreatorCopy.postureHandheldController)
            }
            Text(CreatorCopy.usagePosturesHint)
                .font(Typography.onboarding(size: 16))
                .foregroundStyle(.white.opacity(0.6))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity)
        }
        .debugUIHotReloadable()
    }

    private func posture(_ pose: OnboardingPostureStill.Pose, title: String) -> some View {
        VStack(spacing: Theme.Layout.night(12)) {
            OnboardingPostureStill(pose: pose)
                .frame(height: Theme.Layout.night(250))
                .opacity(pose == .attached && hidesFirstProduct ? 0 : 1)
                .anchorPreference(key: OnboardingPostureAnchor.self, value: .bounds) {
                    pose == .attached ? $0 : nil
                }
                .accessibilityHidden(true)
                // Keep the wrist below the product clear of the shared label baseline.
                .padding(.bottom, Theme.Layout.night(46))
            Text(title)
                .font(Typography.onboarding(size: 16, weight: .medium))
                .multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true)
                .frame(height: Theme.Layout.night(44), alignment: .top)
        }
        .frame(maxWidth: .infinity)
    }
}

/// Reuse the current animation posters; no alternative illustrated materials.
struct OnboardingPostureStill: View {
    enum Pose { case attached, expanded, handheld }
    let pose: Pose

    static let screen = poster("collection", crop: OnboardingMotionGeometry.collectionBounds)
    private static let expandedCrop = CGRect(x: 1553, y: 1158, width: 821, height: 938)
    static let expandedScreen = poster("posture-expanded", crop: expandedCrop,
                                      sourceSize: CGSize(width: 3840, height: 2400))
    static let controller = poster("split", crop: OnboardingMotionGeometry.controllerBounds)

    var body: some View {
        GeometryReader { geometry in
            let screenSize = OnboardingMotionGeometry.collectionBounds.size
            let controllerSize = OnboardingMotionGeometry.controllerBounds.size
            let baseScale = min(geometry.size.width / screenSize.width, geometry.size.height / screenSize.height)
            let handheld = pose == .handheld
            // Balance the complete handheld silhouette against the two screen thumbnails.
            let scale = baseScale * (handheld ? 0.72 : OnboardingPosturesLayout.screenThumbnailScale)
            // Match the enlarged illustration to its calibrated hand/device ratio.
            let gripScale: CGFloat = handheld ? OnboardingHoldingHand.enlargement / 1.1 : 1
            let deviceScale = scale * gripScale
            let size = handheld ? controllerSize : (pose == .expanded
                ? CGSize(width: screenSize.width, height: screenSize.width * Self.expandedCrop.height / Self.expandedCrop.width)
                : screenSize)
            ZStack {
                if handheld {
                    OnboardingHoldingHand(front: false)
                        .frame(width: controllerSize.height * scale, height: controllerSize.width * scale)
                        // Seat the index finger behind the controller edge.
                        .offset(x: -controllerSize.height * scale * 0.06)
                }
                Image(nsImage: handheld ? Self.controller : (pose == .expanded ? Self.expandedScreen : Self.screen))
                .resizable()
                .frame(width: size.width * deviceScale, height: size.height * deviceScale)
                .mask {
                    OnboardingScreenFadeMask(screenFraction: pose == .expanded ? 0.5 : 0.58,
                                               strength: handheld ? 0 : 1)
                }
                .rotationEffect(.degrees(handheld ? -90 : 0))
                // Grow about the joystick center (20% down the vertical grip).
                .offset(y: handheld ? controllerSize.width * scale * (gripScale - 1) * 0.3 : 0)
                if handheld {
                    OnboardingHoldingHand(front: true)
                        .frame(width: controllerSize.height * scale, height: controllerSize.width * scale)
                }
            }
                // The wrist extends below the controller; center the full grip rather than the device alone.
                .offset(x: handheld ? Theme.Layout.night(12) : 0,
                        y: handheld ? Theme.Layout.night(2) : 0)
                .frame(width: geometry.size.width, height: geometry.size.height)
        }
    }

    private static func poster(_ resource: String, crop: CGRect,
                               sourceSize: CGSize = OnboardingMotionGeometry.sourceSize) -> NSImage {
        guard let url = Bundle.main.url(forResource: "OnboardingMotion-" + resource, withExtension: "jpg"),
              let image = NSImage(contentsOf: url),
              let pixels = image.cgImage(forProposedRect: nil, context: nil, hints: nil) else {
            preconditionFailure("Missing onboarding posture poster: \(resource)")
        }
        let source = sourceSize
        let pixelCrop = CGRect(x: crop.minX * CGFloat(pixels.width) / source.width,
                               y: crop.minY * CGFloat(pixels.height) / source.height,
                               width: crop.width * CGFloat(pixels.width) / source.width,
                               height: crop.height * CGFloat(pixels.height) / source.height)
        guard let cropped = pixels.cropping(to: pixelCrop) else {
            preconditionFailure("Invalid onboarding posture crop: \(resource)")
        }
        return NSImage(cgImage: cropped, size: crop.size)
    }
}

/// A straight vertical fade softens the screen while keeping the hinge and controls opaque.
/// The transfer shares this mask to keep its thumbnail endpoint consistent.
struct OnboardingScreenFadeMask: View, Animatable {
    var screenFraction: CGFloat = 0.58
    var strength: CGFloat = 1

    nonisolated var animatableData: CGFloat {
        get { strength }
        set { strength = newValue }
    }

    var body: some View {
        LinearGradient(stops: [
            .init(color: .white.opacity(1 - 0.88 * strength), location: 0),
            .init(color: .white.opacity(1 - 0.65 * strength), location: screenFraction * 0.5),
            .init(color: .white, location: screenFraction),
            .init(color: .white, location: 1)
        ], startPoint: .top, endPoint: .bottom)
    }
}
