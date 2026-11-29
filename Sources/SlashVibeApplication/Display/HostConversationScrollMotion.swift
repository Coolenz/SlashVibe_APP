import SlashVibeDeviceProtocols
import Foundation

/// Time-based motion; the device reports direction changes, never scroll steps.
struct HostConversationScrollMotion {
    enum Direction { case up, down }
    private struct Stroke {
        let direction: Direction
        let beganAt: TimeInterval
        var lastFrameAt: TimeInterval
        var releasedAt: TimeInterval?
        var releaseSpeed: Double = 0
        var releaseDuration: TimeInterval = 0
        var remainder: Double = 0
        var travelled: Double = 0
        var releaseDistance: Double?
    }
    static let baseSpeed: Double = 480
    static let maximumSpeed: Double = baseSpeed * 4
    static let minimumTapDistance: Double = 144
    private var stroke: Stroke?
    var isActive: Bool { stroke != nil }

    mutating func begin(_ direction: Direction, now: TimeInterval) {
        // Reversal discards the old trajectory: no old-direction backlog.
        stroke = Stroke(direction: direction, beganAt: now, lastFrameAt: now)
    }

    mutating func end(now: TimeInterval) {
        guard var current = stroke, current.releasedAt == nil else { return }
        current.releasedAt = now
        current.releaseSpeed = Self.holdSpeed(elapsed: max(0, now - current.beganAt))
        let age = max(0, now - current.beganAt)
        if age < 0.2 {
            // Finish a short tap over ~220ms with a useful minimum displacement.
            // Hermite velocity joins the current speed and ends at zero.
            let remaining = max(0, Self.minimumTapDistance - current.travelled)
            current.releaseDuration = max(0.1, 0.22 - age, 1.5 * remaining / Self.maximumSpeed)
            current.releaseDistance = remaining
            current.releaseSpeed = min(current.releaseSpeed, 3 * remaining / current.releaseDuration)
        } else {
            current.releaseDuration = 0.08
        }
        stroke = current
    }

    mutating func cancel() { stroke = nil }

    mutating func advance(now: TimeInterval) -> Int {
        guard var current = stroke else { return 0 }
        let elapsed = max(0, min(0.05, now - current.lastFrameAt))
        current.lastFrameAt = now
        let speed: Double
        if let releasedAt = current.releasedAt {
            let progress = (now - releasedAt) / current.releaseDuration
            guard progress < 1 else { stroke = nil; return 0 }
            if let distance = current.releaseDistance {
                let u = max(0, progress - elapsed / (2 * current.releaseDuration))
                speed = min(Self.maximumSpeed, max(0, current.releaseSpeed * (3 * u * u - 4 * u + 1)
                    + distance / current.releaseDuration * (6 * u - 6 * u * u)))
            } else {
                speed = current.releaseSpeed * pow(max(0, 1 - progress), 2)
            }
        } else {
            speed = Self.holdSpeed(elapsed: max(0, now - current.beganAt))
        }
        let displacement = speed * elapsed + current.remainder
        let pixels = Int(displacement)
        current.remainder = displacement - Double(pixels)
        current.travelled += Double(pixels)
        stroke = current
        return current.direction == .down ? pixels : -pixels
    }

    private static func holdSpeed(elapsed: TimeInterval) -> Double {
        let onset = min(1, elapsed / 0.06)
        // Hold the base speed for one second, then ramp to 4x over half a second.
        let acceleration = min(1, max(0, elapsed - 1.0) / 0.5)
        return (baseSpeed + (maximumSpeed - baseSpeed) * acceleration) * onset
    }
}
