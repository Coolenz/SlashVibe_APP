import CoreGraphics
import Foundation

/// Slash lean shared by SlashVibeWordmark and selected sidebar nav art.
///
/// Brand gene: the acute angle between the horizontal base and the slanted
/// edge is **69.65°** (measured from `slashvibe-logo-source.png`). Relative to
/// vertical that is ≈ 20.35° of lean. Do not confuse with the old approximate
/// `7.5/21` ratio (~70.35°), which was slightly too upright.
enum NavSlashGeometry {
    /// Acute angle between horizontal base and slanted edge (degrees).
    static let angleFromHorizontalDegrees: CGFloat = 69.65

    /// Horizontal shift from bottom to top of the left edge: `cot(69.65°)`.
    static let slantRatio: CGFloat = 1 / CGFloat(tan(Double(angleFromHorizontalDegrees) * .pi / 180))

    static let slashWidth: CGFloat = 4

    static func slantOffset(for height: CGFloat) -> CGFloat {
        slantRatio * height
    }

    static func slashRect(in rect: CGRect) -> CGRect {
        CGRect(
            x: rect.minX,
            y: rect.minY,
            width: slashWidth + slantOffset(for: rect.height),
            height: rect.height
        )
    }
}
