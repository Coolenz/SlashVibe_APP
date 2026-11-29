import SwiftUI

/// A translucent color correction on the existing footage, projected from its
/// camera per frame. Preserve the physical switch shading rather than repaint it.
enum OnboardingSwitchMask {
    private static let frames: [String: [[[Double]]]] = {
        guard let url = Bundle.main.url(forResource: "OnboardingMotion-switch-mask", withExtension: "json") else {
            preconditionFailure("Missing onboarding switch mask")
        }
        do {
            let value = try JSONDecoder().decode([String: [[[Double]]]].self, from: Data(contentsOf: url))
            for name in ["collection", "agent-transfer", "split", "button1", "button2", "button3", "up", "down", "left", "right", "scroll", "request", "result"] {
                guard let clip = value[name], !clip.isEmpty,
                      clip.allSatisfy({ ($0.isEmpty || $0.count >= 3) && $0.allSatisfy { $0.count == 2 && $0.allSatisfy(\.isFinite) } }) else {
                    preconditionFailure("Invalid onboarding switch mask: \(name)")
                }
            }
            return value
        } catch { preconditionFailure("Invalid switch mask: \(error)") }
    }()

    static func path(resource: String, seconds: TimeInterval, holdingPoster: Bool, in frame: CGRect) -> CGPath {
        guard let clip = frames[resource] else {
            preconditionFailure("Missing onboarding switch mask: \(resource)")
        }
        let index = holdingPoster ? clip.count - 1 : OnboardingMotionGeometry.frameIndex(at: seconds, count: clip.count)
        let path = CGMutablePath()
        for (i, point) in clip[index].enumerated() {
            let value = CGPoint(x: frame.minX + point[0] / 1280 * frame.width,
                                y: frame.minY + point[1] / 800 * frame.height)
            if i == 0 { path.move(to: value) } else { path.addLine(to: value) }
        }
        path.closeSubpath()
        return path
    }
}

struct OnboardingEndpointSwitchTint: View {
    @ObserveDebugUIHotReload private var uiHotReload
    let crop: CGRect
    var body: some View {
        Group {
            GeometryReader { geometry in
                let scale = min(geometry.size.width / crop.width, geometry.size.height / crop.height)
                let frame = CGRect(x: -crop.minX * scale, y: -crop.minY * scale, width: 1280 * scale, height: 800 * scale)
                Path(OnboardingSwitchMask.path(resource: "split", seconds: 0, holdingPoster: true, in: frame))
                    .fill(Theme.Colors.logoAccent.opacity(0.34))
            }
            .allowsHitTesting(false).accessibilityHidden(true)
        }.debugUIHotReloadable()
    }
}
