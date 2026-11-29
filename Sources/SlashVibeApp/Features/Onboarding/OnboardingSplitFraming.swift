import Foundation
import CoreGraphics

/// Presentation-only framing, applied directly to the movie layer. Keeping the
/// playback clock out of SwiftUI avoids rebuilding the tutorial at video rate.
struct OnboardingSplitFraming: Equatable {
    /// Frame 32 is the settled controller; the remaining 1.4s is a static tail.
    static let teachingRevealTime: TimeInterval = 1.28

    let origin: CGRect
    let target: CGRect
    let viewport: CGSize

    func frame(at seconds: TimeInterval, in bounds: CGRect) -> CGRect {
        let progress = OnboardingPosturesLayout.splitExpansionProgress(at: seconds)
        let width = origin.width + (target.width - origin.width) * progress
        let height = origin.height + (target.height - origin.height) * progress
        let center = CGPoint(x: origin.midX + (target.midX - origin.midX) * progress,
                             y: origin.midY + (target.midY - origin.midY) * progress)
        return CGRect(x: bounds.minX + (center.x - width / 2) / viewport.width * bounds.width,
                      y: bounds.minY + (center.y - height / 2) / viewport.height * bounds.height,
                      width: width / viewport.width * bounds.width,
                      height: height / viewport.height * bounds.height)
    }
}
