import SwiftUI

/// The same shape for orb ↔ panel. `progress` 0 = orb, 1 = panel; as `animatableData`
/// it is interpolated once by SwiftUI, and each frame computes the shape and the opacity of the two content layers from the interpolated progress.
///
/// - Shape: with the anchor corner as origin, width and height grow together from the orb diameter to the panel size; the corner radius transitions from diameter / 2
///   to the panel corner radius (no more than half the short side; the elongated phase is a capsule). The arc at the anchor corner starts concentric with the orb,
///   and the orb itself does not move on screen.
/// - The orb mark fades out in the early phase; the panel content is laid out once at the panel's final size, clipped by the shape, and fades in during the later phase;
///   neither stretches with the shape.
struct IslandMorphSurface<Emblem: View, Panel: View>: View, Animatable {
    var progress: Double
    let diameter: CGFloat
    let panelSize: CGSize
    let anchor: IslandExpansionAnchor
    let emblem: Emblem
    /// nil = stable collapsed state, no panel content mounted.
    let panel: Panel?

    /// Early-phase progress taken by the orb mark fading out.
    private static var emblemFadeEnd: Double { 0.35 }
    /// Progress at which the panel content starts fading in.
    private static var panelFadeStart: Double { 0.4 }

    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    private var alignment: Alignment {
        anchor == .leading ? .topLeading : .topTrailing
    }

    var body: some View {
        let p = min(max(progress, 0), 1)
        let width = diameter + (panelSize.width - diameter) * p
        let height = diameter + (panelSize.height - diameter) * p
        let targetRadius = diameter / 2 + (Theme.Radius.card - diameter / 2) * p
        let shape = RoundedRectangle(
            cornerRadius: min(targetRadius, min(width, height) / 2),
            style: .continuous
        )
        let emblemOpacity = max(0, 1 - p / Self.emblemFadeEnd)
        let panelOpacity = max(0, (p - Self.panelFadeStart) / (1 - Self.panelFadeStart))

        ZStack(alignment: alignment) {
            if let panel {
                panel
                    .frame(width: panelSize.width, height: panelSize.height)
                    .opacity(panelOpacity)
            }
        }
        .frame(width: width, height: height, alignment: alignment)
        .clipShape(shape)
        .floatingSurface(shape, fill: Theme.Colors.islandSurface, castsShadow: false)
        // The mark is not clipped: the status marker rides on the circumference, half outside the circle.
        .overlay(alignment: alignment) {
            if emblemOpacity > 0 {
                emblem
                    .frame(width: diameter, height: diameter)
                    .opacity(emblemOpacity)
            }
        }
    }
}
