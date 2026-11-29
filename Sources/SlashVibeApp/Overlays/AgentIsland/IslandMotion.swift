import SwiftUI

/// Motion parameters of the Agent Island. Orb ↔ panel is the orb itself morphing (`IslandMorphSurface`); card details
/// use the same in-place collapse as the main window (`OverlayMotion.disclosureReveal` extends from the top edge), and the arrow rotates in
/// the same transaction as the content. Durations keep the Island convention (open 0.24s, close 0.18s, card 0.28s),
/// and curves match the main window: ease-out to expand, ease-in to collapse.
///
/// Only SwiftUI's native one-shot interpolation is used: no `TimelineView` is started, no ObservableObject is published per frame,
/// and the full card tree is not repeatedly measured during animation.
enum IslandMotion {
    static let openDuration: TimeInterval = 0.24
    static let closeDuration: TimeInterval = 0.18
    static let cardDuration: TimeInterval = 0.28

    static let hover = Animation.easeOut(duration: 0.12)

    static func surfaceDuration(toward surface: AgentIslandSurface) -> TimeInterval {
        switch surface {
        case .idle: return closeDuration
        case .peek: return openDuration
        }
    }

    static func surface(toward surface: AgentIslandSurface) -> Animation {
        switch surface {
        case .idle: return .easeIn(duration: closeDuration)
        case .peek: return .easeOut(duration: openDuration)
        }
    }

    /// Card expand / collapse; nil under `reduceMotion` (lands instantly), the same convention as `OverlayMotion.disclosure`.
    static func card(expanding: Bool, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return expanding ? .easeOut(duration: cardDuration) : .easeIn(duration: cardDuration)
    }
}

/// Which upper corner of the panel the orb sits at: `.leading` = upper left (the panel grows to the lower right),
/// `.trailing` = upper right (grows to the lower left).
enum IslandExpansionAnchor: Equatable {
    case leading
    case trailing

    /// A circle center in the left half of the visible screen area or exactly in the middle → expands to the lower right; right half → expands to the lower left. The default position is
    /// top center; the exact middle is assigned to the left half with a 1pt tolerance, so the default position always expands to the lower right.
    static func resolve(circleMidX: CGFloat, screenMidX: CGFloat) -> Self {
        circleMidX <= screenMidX + 1 ? .leading : .trailing
    }
}

/// Panel geometry of the two endpoints; Peek content is always laid out once at the target size.
struct IslandSurfaceGeometry: Equatable {
    var size: CGSize
    var cornerRadius: CGFloat

    static func target(for surface: AgentIslandSurface, size: CGSize) -> Self {
        switch surface {
        case .idle:
            return IslandSurfaceGeometry(size: size, cornerRadius: size.height / 2)
        case .peek:
            return IslandSurfaceGeometry(size: size, cornerRadius: Theme.Radius.card)
        }
    }

    static func interpolate(
        from source: Self,
        to target: Self,
        progress: CGFloat
    ) -> Self {
        let progress = min(max(progress, 0), 1)
        return IslandSurfaceGeometry(
            size: CGSize(
                width: lerp(source.size.width, target.size.width, progress),
                height: lerp(source.size.height, target.size.height, progress)
            ),
            cornerRadius: lerp(source.cornerRadius, target.cornerRadius, progress)
        )
    }

    private static func lerp(_ source: CGFloat, _ target: CGFloat, _ progress: CGFloat) -> CGFloat {
        source + (target - source) * progress
    }
}
