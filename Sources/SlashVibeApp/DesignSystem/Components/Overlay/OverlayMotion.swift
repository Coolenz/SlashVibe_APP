import SwiftUI

/// Appear and disappear motion of floating layers, dialogs, and in-place collapse. Values come from the "Motion" table in section 6 of the "Frontend Logic and Delivery Notes":
/// - Dialog: open 180ms ease-out, opacity 0→1, scale 0.98→1, dim fades in together; close 120ms ease-in in reverse.
/// - Avatar menu, status panel, dropdown menu: expand from the side of the trigger point, height and opacity change together, 160ms ease-out; collapse 120ms ease-in.
/// - In-place collapse (technical details, "N more", in-card expansion) reuses the floating layer's duration and easing; arrow rotation and content are in the same animation.
/// When the system has "Reduce Motion" on, it switches directly (`reduceMotion` true gives a transition with no animation / nil animation).
enum OverlayMotion {
    static let dialogIn = Animation.easeOut(duration: 0.18)
    static let dialogOut = Animation.easeIn(duration: 0.12)
    static let popoverIn = Animation.easeOut(duration: 0.16)
    static let popoverOut = Animation.easeIn(duration: 0.12)

    /// Dialog transition. Inside the dialog, the dim layer and the card are faded and scaled separately per `\.overlayPresentation`.
    static func dialog(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let modifier = AnyTransition.modifier(active: OverlayPresentation(progress: 0), identity: OverlayPresentation(progress: 1))
        return .asymmetric(insertion: modifier.animation(dialogIn), removal: modifier.animation(dialogOut))
    }

    /// Floating layer transition: `edge` is the side where the trigger row sits (avatar menu on top `.top`, status panel at the bottom `.bottom`), and it expands from this side.
    /// The expansion progress is also written to `\.popoverPresentation`, and the arrow in the floating layer rotates in sync with the trigger row's arrow accordingly.
    static func popover(from edge: VerticalEdge, reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let modifier = AnyTransition.modifier(active: PopoverReveal(progress: 0, edge: edge),
                                              identity: PopoverReveal(progress: 1, edge: edge))
        return .asymmetric(insertion: modifier.animation(popoverIn), removal: modifier.animation(popoverOut))
    }

    /// Floating layer transition that drives only progress and draws no mask: the expansion direction is known only after the height is measured (a dropdown near the window bottom goes up),
    /// and the floating layer itself reads `\.popoverPresentation` to call `popoverReveal(progress:from:)`.
    static func popoverProgress(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        let modifier = AnyTransition.modifier(active: PopoverPresentation(progress: 0), identity: PopoverPresentation(progress: 1))
        return .asymmetric(insertion: modifier.animation(popoverIn), removal: modifier.animation(popoverOut))
    }

    /// Expand / collapse animation of in-place collapse; for `withAnimation` or `.animation(_:value:)`.
    static func disclosure(expanding: Bool, reduceMotion: Bool) -> Animation? {
        guard !reduceMotion else { return nil }
        return expanding ? popoverIn : popoverOut
    }

    /// Transition of in-place collapse content: stretches down from the top edge while fading in; the duration follows the `disclosure` animation that triggers it.
    static func disclosureReveal(reduceMotion: Bool) -> AnyTransition {
        guard !reduceMotion else { return .identity }
        return .modifier(active: Reveal(progress: 0, edge: .top), identity: Reveal(progress: 1, edge: .top))
    }
}

/// Dialog appearance progress (0 = not yet shown, 1 = fully shown), written into the environment frame by frame by the transition and read inside the dialog.
private struct OverlayPresentation: ViewModifier, Animatable {
    var progress: Double
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.overlayPresentation, progress)
    }
}

/// Floating layer expansion progress, written into the environment frame by frame by the transition.
private struct PopoverPresentation: ViewModifier, Animatable {
    var progress: Double
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.environment(\.popoverPresentation, progress)
    }
}

/// Floating layer expansion: the mask stretches open from the trigger row's side and fades in, with the progress also written into the environment.
private struct PopoverReveal: ViewModifier, Animatable {
    var progress: Double
    let edge: VerticalEdge
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content
            .environment(\.popoverPresentation, progress)
            .popoverReveal(progress: progress, from: edge)
    }
}

private struct Reveal: ViewModifier, Animatable {
    var progress: Double
    let edge: VerticalEdge
    nonisolated var animatableData: Double {
        get { progress }
        set { progress = newValue }
    }

    func body(content: Content) -> some View {
        content.popoverReveal(progress: progress, from: edge)
    }
}

extension View {
    /// Stretches open by height from the `edge` side by `progress` (0…1) and fades in. 40pt of extra margin on the left, right, and far end so the shadow is not cut off.
    func popoverReveal(progress: Double, from edge: VerticalEdge) -> some View {
        let anchor: UnitPoint = edge == .top ? .top : .bottom
        return mask {
            Rectangle()
                .padding(.horizontal, -40)
                .padding(edge == .top ? .bottom : .top, -40)
                .scaleEffect(x: 1, y: max(progress, 0.001), anchor: anchor)
        }
        .opacity(progress)
    }
}

private struct OverlayPresentationKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}

private struct PopoverPresentationKey: EnvironmentKey {
    static let defaultValue: Double? = nil
}

extension EnvironmentValues {
    /// Appearance progress when a dialog is driven by the `OverlayMotion.dialog` transition; nil means no transition drives it (the dialog runs its own open animation).
    var overlayPresentation: Double? {
        get { self[OverlayPresentationKey.self] }
        set { self[OverlayPresentationKey.self] = newValue }
    }

    /// Expansion progress when a floating layer is driven by the `OverlayMotion.popover` / `popoverProgress` transition; nil means no transition drives it (treated as fully expanded).
    var popoverPresentation: Double? {
        get { self[PopoverPresentationKey.self] }
        set { self[PopoverPresentationKey.self] = newValue }
    }
}
