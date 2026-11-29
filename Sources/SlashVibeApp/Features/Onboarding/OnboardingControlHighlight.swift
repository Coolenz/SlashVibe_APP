import SwiftUI

/// Measured from the packaged movie frames. This overlay
/// only explains the requested input; it never marks a hardware action complete.
struct OnboardingControlHighlight: View {
    @ObserveDebugUIHotReload private var uiHotReload
    enum Pose: String { case collection, controller }
    let pose: Pose
    let crop: CGRect
    let motion: String?
    @ObservedObject var playback: OnboardingPlaybackClock
    var holdsHighlight = false

    struct MotionFrame: Decodable {
        let motion: String
        let amount: Double
        let points: [[Double]]
    }
    private static let frames: [String: [MotionFrame]] = {
        guard let url = Bundle.main.url(forResource: "OnboardingMotion-guidance-frames", withExtension: "json") else {
            preconditionFailure("Missing frame-synchronized onboarding guidance")
        }
        do {
            let value = try JSONDecoder().decode([String: [MotionFrame]].self, from: Data(contentsOf: url))
            for name in ["button1", "button2", "button3", "up", "down", "left", "right", "scroll", "request", "result"] {
                guard let clip = value[name], !clip.isEmpty,
                      clip.allSatisfy({ $0.amount.isFinite && (0...1).contains($0.amount) && $0.points.count >= 3 && $0.points.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) }) else {
                    preconditionFailure("Invalid guidance frames: \(name)")
                }
            }
            return value
        } catch { preconditionFailure("Invalid guidance frames: \(error)") }
    }()

    private var frame: MotionFrame? {
        guard pose == .controller, !holdsHighlight, let motion, let clip = Self.frames[motion] else { return nil }
        // AVPlayer's item time is authoritative, including loop wraps and pause.
        let seconds = playback.sample.resource == motion ? playback.sample.seconds : 0
        return Self.interpolatedFrame(in: clip, at: seconds)
    }

    /// The movie remains 25fps; interpolate presentation cues at the player's
    /// faster clock without guessing playback time or animating loop resets.
    static func interpolatedFrame(in clip: [MotionFrame], at seconds: TimeInterval) -> MotionFrame {
        precondition(!clip.isEmpty && seconds.isFinite)
        let position = min(max(seconds * 25, 0), Double(clip.count - 1))
        let index = OnboardingMotionGeometry.frameIndex(at: seconds, count: clip.count)
        let a = clip[index], b = clip[min(index + 1, clip.count - 1)]
        // Composite clips change the highlighted control at this boundary.
        guard a.motion == b.motion, a.points.count == b.points.count else { return a }
        let fraction = min(max(position - Double(index), 0), 1)
        let points = zip(a.points, b.points).map { start, end in
            [start[0] + (end[0] - start[0]) * fraction,
             start[1] + (end[1] - start[1]) * fraction]
        }
        return MotionFrame(motion: a.motion,
                           amount: a.amount + (b.amount - a.amount) * fraction,
                           points: points)
    }

    static let outlines: [String: [String: [[Double]]]] = {
        guard let url = Bundle.main.url(forResource: "OnboardingMotion-guidance", withExtension: "json") else {
            preconditionFailure("Missing onboarding control outlines")
        }
        do {
            let result = try JSONDecoder().decode([String: [String: [[Double]]]].self, from: Data(contentsOf: url))
            for pose in [Pose.collection, .controller] {
                for key in ["button1", "button2", "button3", "joystick"] {
                    guard let points = result[pose.rawValue]?[key], points.count >= 3,
                          points.allSatisfy({ $0.count == 2 && $0.allSatisfy(\.isFinite) }) else {
                        preconditionFailure("Invalid onboarding outline: \(pose.rawValue)/\(key)")
                    }
                }
            }
            return result
        } catch {
            preconditionFailure("Invalid onboarding control outlines: \(error)")
        }
    }()

    private var control: String? {
        switch motion {
        case "button1", "button2", "button3": return motion
        case "up", "down", "left", "right", "scroll", "result": return "joystick"
        default: return nil
        }
    }

    var body: some View {
        Group {
            GeometryReader { geometry in
                if let control, let neutral = Self.outlines[pose.rawValue]?[control] {
                    let sample = frame
                    let points = sample?.points ?? neutral
                    let amount = sample?.amount ?? 1
                    let currentMotion = sample?.motion ?? motion
                    let scale = min(geometry.size.width / crop.width, geometry.size.height / crop.height)
                    let x = (geometry.size.width - crop.width * scale) / 2
                    let y = (geometry.size.height - crop.height * scale) / 2
                    let outline = Path { path in
                        for (index, point) in points.enumerated() {
                            let position = CGPoint(x: x + (point[0] - crop.minX) * scale,
                                                   y: y + (point[1] - crop.minY) * scale)
                            if index == 0 { path.move(to: position) } else { path.addLine(to: position) }
                        }
                        path.closeSubpath()
                    }
                    if control == "joystick" {
                        let bounds = outline.boundingRect
                        // Only the center follows the projected travel. Keep the glow
                        // and dot at neutral size; joystick guidance must not pulse
                        // or inherit keycap compression/perspective size changes.
                        let neutralWidth = (neutral.map { $0[0] }.max()! - neutral.map { $0[0] }.min()!) * scale
                        let neutralHeight = (neutral.map { $0[1] }.max()! - neutral.map { $0[1] }.min()!) * scale
                        // Use the projected top crest, not the mesh silhouette (which
                        // includes the rounded sidewall). Clip AFTER shading so neither
                        // the gradient nor its antialiasing can expand the movable cap.
                        let start: UnitPoint = currentMotion == "down" ? .bottom :
                            currentMotion == "left" ? .leading : currentMotion == "right" ? .trailing : .top
                        let end: UnitPoint = currentMotion == "down" ? .top :
                            currentMotion == "left" ? .trailing : currentMotion == "right" ? .leading : .bottom
                        Rectangle()
                            // Two independent falloffs: directional diffusion near the
                            // diameter, multiplied by radial diffusion toward the center.
                            // The entire half-surface remains lit; there is no inner cutout.
                            .fill(LinearGradient(
                                stops: [.init(color: Theme.Colors.logoAccent.opacity(0.90), location: 0),
                                        .init(color: Theme.Colors.logoAccent.opacity(0.72), location: 0.25),
                                        .init(color: Theme.Colors.logoAccent.opacity(0.38), location: 0.45),
                                        .init(color: Theme.Colors.logoAccent.opacity(0.10), location: 0.60),
                                        .init(color: .clear, location: 0.72)],
                                startPoint: start, endPoint: end))
                            .mask {
                                RadialGradient(
                                    stops: [.init(color: .white.opacity(0.32), location: 0),
                                            .init(color: .white.opacity(0.43), location: 0.40),
                                            .init(color: .white.opacity(0.72), location: 0.72),
                                            .init(color: .white, location: 1)],
                                    center: .center, startRadius: 0,
                                    endRadius: min(neutralWidth, neutralHeight) / 2)
                            }
                            .frame(width: neutralWidth, height: neutralHeight)
                            .position(x: bounds.midX, y: bounds.midY)
                            .clipShape(outline)
                            .opacity(amount)
                        // The cue travels from center toward the crescent, separately
                        // from the small physical planar travel of the joystick.
                        let direction = CGVector(
                            dx: currentMotion == "left" ? -1 : currentMotion == "right" ? 1 : 0,
                            dy: currentMotion == "up" ? -1 : currentMotion == "down" ? 1 : 0)
                        Image("OnboardingJoystickDot").resizable()
                            .frame(width: neutralWidth * 10.974 / 107, height: neutralHeight * 10.974 / 107)
                            .position(x: bounds.midX + direction.dx * neutralWidth * 0.5 * 0.82 * amount,
                                      y: bounds.midY + direction.dy * neutralHeight * 0.5 * 0.82 * amount)
                    } else {
                        outline.fill(Theme.Colors.logoAccent.opacity(0.25 * amount))
                    }
                }
            }
            .allowsHitTesting(false)
            .accessibilityHidden(true)
        }.debugUIHotReloadable()
    }
}
