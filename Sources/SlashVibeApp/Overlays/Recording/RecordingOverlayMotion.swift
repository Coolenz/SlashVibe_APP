import CoreGraphics
import Foundation
import SlashVibeDomain

enum RecordingOverlayMotion {
    static func cubicEase(_ value: Double) -> Double {
        let t = max(0, min(1, value))
        return t < 0.5 ? 4 * t * t * t : 1 - pow(-2 * t + 2, 3) / 2
    }

    static func checkEase(_ value: Double) -> Double {
        let x = max(0, min(1, value))
        if x == 0 || x == 1 { return x }
        // HTML check-in: cubic-bezier(.2, .7, .2, 1).
        var low = 0.0, high = 1.0
        for _ in 0..<16 {
            let t = (low + high) / 2, inverse = 1 - t
            let position = 0.6 * inverse * inverse * t + 0.6 * inverse * t * t + t * t * t
            if position < x { low = t } else { high = t }
        }
        let t = (low + high) / 2, inverse = 1 - t
        return 2.1 * inverse * inverse * t + 3 * inverse * t * t + t * t * t
    }

    /// Perimeter sampling spreads the slash's four corners evenly onto the
    /// dot's eight vertices, keeping the quad-to-dot morph continuous.
    static func slashVertices(index: Int, length: CGFloat) -> [CGPoint] {
        precondition((0..<9).contains(index))
        let x = CGFloat(index - 4) * 7.5
        let shift = length / (2 * tan(69.65 * .pi / 180))
        let halfThickness: CGFloat = 1.68
        let corners = [CGPoint(x: x + shift - halfThickness, y: -length / 2),
                       CGPoint(x: x + shift + halfThickness, y: -length / 2),
                       CGPoint(x: x - shift + halfThickness, y: length / 2),
                       CGPoint(x: x - shift - halfThickness, y: length / 2)]
        let edges = (0..<4).map { i in
            hypot(corners[(i + 1) % 4].x - corners[i].x, corners[(i + 1) % 4].y - corners[i].y)
        }
        let perimeter = edges.reduce(0, +)
        return (0..<8).map { vertex in
            var distance = perimeter * CGFloat(vertex) / 8
            var edge = 0
            while edge < 3 && distance > edges[edge] { distance -= edges[edge]; edge += 1 }
            let a = corners[edge], b = corners[(edge + 1) % 4]
            let t = distance / edges[edge]
            return CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
        }
    }

    static func ringVertices(index: Int, length: CGFloat, formation: Double, spin: Double, collapse: Double) -> [CGPoint] {
        let from = slashVertices(index: index, length: length)
        let angle = -.pi / 2 + Double(index) * 2 * .pi / 9 + spin
        let x = cos(angle) * 13.2, y = sin(angle) * 11.7
        let morph = cubicEase(formation), remaining = 1 - cubicEase(collapse)
        return from.enumerated().map { vertex, point in
            let dotAngle = -.pi / 2 + Double(vertex) * .pi / 4
            let targetX = x + cos(dotAngle) * 1.62, targetY = y + sin(dotAngle) * 1.62
            return CGPoint(x: (point.x + (targetX - point.x) * morph) * remaining,
                           y: (point.y + (targetY - point.y) * morph) * remaining)
        }
    }

    /// Same normalized dB envelope as the HTML at its default sensitivity 1.25.
    /// Only presentation gain changes; capture/ASR input remains untouched.
    static func speechDrive(_ sample: AudioLevelSample) -> Double {
        let rms = max(0, min(1, sample.level / 10))
        guard rms > 0 else { return 0 }
        let db = 20 * log10(max(0.00001, rms)) + 20 * log10(1.25)
        let level = max(0, min(1, (db + 60) / 42))
        return pow(max(0, min(1, (level - 0.11) / 0.89)), 1.08)
    }

    static func beamLength(index: Int, samples: [AudioLevelSample]) -> CGFloat {
        precondition((0..<9).contains(index))
        // Five brand beam heights interpolated into nine beams; the beam group
        // renders at 0.8 inside the capsule's 0.75 reference scale.
        let profile = [12.17 / 43.13, (12.17 + 29.46) / (2 * 43.13),
                       29.46 / 43.13, (29.46 + 43.13) / (2 * 43.13), 1,
                       (29.46 + 43.13) / (2 * 43.13), 29.46 / 43.13,
                       (12.17 + 29.46) / (2 * 43.13), 12.17 / 43.13]
        let rest = profile[index] * 16
        let scale = 0.8 * 0.75
        guard let latest = samples.last else { return CGFloat(rest * scale) }
        let current = speechDrive(latest)
        // Real captured volume history replaces the optional frequency weighting.
        // Retain the HTML's left-to-right wave without inventing frequency data.
        let now = latest.capturedAt
        func historicalDrive(delay: Double) -> Double {
            let target = now.addingTimeInterval(-delay)
            guard let first = samples.first, target >= first.capturedAt else { return 0 }
            let sample = samples.last(where: { $0.capturedAt <= target }) ?? latest
            return speechDrive(sample)
        }
        let delayed = (0..<9).map { beam in
            let delay = (4 - Double(beam) / 2) * 0.06
            return historicalDrive(delay: delay) * 0.78 + historicalDrive(delay: delay + 0.028) * 0.22
        }
        let mean = delayed.reduce(0, +) / 9
        let range = max(0.12, (delayed.max() ?? 0) - (delayed.min() ?? 0))
        let envelope = pow(max(current, delayed.max() ?? 0), 0.65)
        let shape = max(0, min(1, 0.5 + 0.54 * (delayed[index] - mean) / range))
        let energy = max(0, min(1, envelope * (0.12 + 0.88 * shape)))
        let activation = max(0, min(1, (max(current, delayed[index]) - 0.015) / (0.12 - 0.015)))
        let smooth = activation * activation * (3 - 2 * activation)
        let target = 5 + 56 * pow(energy, 0.85)
        // Keep the idle mark and the real RMS response; soften only the excursion.
        return CGFloat((rest + (target - rest) * smooth * 0.85) * scale)
    }
}
