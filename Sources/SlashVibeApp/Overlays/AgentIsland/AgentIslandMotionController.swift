import Combine
import Foundation
import SlashVibeDeviceProtocols
import SwiftUI

/// Coordinates endpoint-only panel sizing with SwiftUI's native interpolation.
///
/// `RenderState.canvasSize` is the panel size a state needs: during a transition
/// the envelope that holds both endpoints, at rest the target surface. The panel
/// frame is derived from it by `AgentIslandOverlayController`; this type never
/// writes the panel. No display-link clock or per-frame publish is involved.
@MainActor
final class AgentIslandMotionController: ObservableObject {
    struct Endpoint: Equatable {
        var presentation: AgentIslandPresentationState
        var geometry: IslandSurfaceGeometry
    }

    struct RenderState: Equatable {
        var source: Endpoint
        var target: Endpoint
        var progress: CGFloat
        var isTransitioning: Bool
        var generation: UInt

        var geometry: IslandSurfaceGeometry {
            IslandSurfaceGeometry.interpolate(
                from: source.geometry,
                to: target.geometry,
                progress: progress
            )
        }

        /// During the transition it is an envelope that can hold both ends; at rest it is the target surface.
        var canvasSize: CGSize {
            guard isTransitioning else { return target.geometry.size }
            return CGSize(
                width: max(source.geometry.size.width, target.geometry.size.width),
                height: max(source.geometry.size.height, target.geometry.size.height)
            )
        }

        static func stable(_ endpoint: Endpoint, generation: UInt) -> Self {
            RenderState(
                source: endpoint,
                target: endpoint,
                progress: 1,
                isTransitioning: false,
                generation: generation
            )
        }
    }

    @Published private(set) var renderState: RenderState
    /// Which upper corner of the panel the orb sits at. Determined once by `anchorResolver` from the orb's position on screen
    /// each time it expands from the circle; collapsing back to the circle reuses the same corner, and it does not change during open/close.
    @Published private(set) var anchor: IslandExpansionAnchor = .leading
    var anchorResolver: (() -> IslandExpansionAnchor)?

    /// One frame (60Hz) left after the target panel is mounted and before the animation starts.
    private static let mountFrameNanoseconds: UInt64 = 16_000_000

    private var completionTask: Task<Void, Never>?
    private var pendingEndpoint: Endpoint?
    private var generation: UInt = 0
    private(set) var isResizing = false

    var isAnimating: Bool { renderState.isTransitioning }

    init(
        initialPresentation: AgentIslandPresentationState,
        initialSize: CGSize
    ) {
        let endpoint = Endpoint(
            presentation: initialPresentation,
            geometry: .target(for: initialPresentation.surface, size: initialSize)
        )
        renderState = .stable(endpoint, generation: 0)
    }

    deinit {
        completionTask?.cancel()
    }

    func request(
        presentation: AgentIslandPresentationState,
        size: CGSize,
        reduceMotion: Bool
    ) {
        guard size.width > 0, size.height > 0 else { return }
        let endpoint = Endpoint(
            presentation: presentation,
            geometry: .target(for: presentation.surface, size: size)
        )

        if reduceMotion {
            completeImmediately(at: endpoint)
            return
        }

        if isResizing {
            completionTask?.cancel()
            completionTask = nil
            pendingEndpoint = nil
            renderState = .stable(endpoint, generation: generation)
            return
        }

        if renderState.isTransitioning {
            updateTransition(with: endpoint)
            return
        }

        let current = renderState.target
        guard current != endpoint else { return }

        // Card projection/accordion changes and live size commits do not start
        // an Island surface morph.
        guard current.presentation.surface != endpoint.presentation.surface else {
            renderState = .stable(endpoint, generation: generation)
            return
        }

        begin(from: current, to: endpoint)
    }

    // MARK: - Live resize

    func setResizing(_ resizing: Bool) {
        isResizing = resizing
    }

    /// The grip owns the NSPanel frame while dragging; keep the SwiftUI endpoint
    /// synchronized.
    func applyLiveSize(_ size: CGSize) {
        guard size.width > 0, size.height > 0 else { return }
        completionTask?.cancel()
        completionTask = nil
        pendingEndpoint = nil

        let presentation = renderState.target.presentation
        let endpoint = Endpoint(
            presentation: presentation,
            geometry: .target(for: presentation.surface, size: size)
        )
        renderState = .stable(endpoint, generation: generation)
    }

    // MARK: - Transition

    private func updateTransition(with endpoint: Endpoint) {
        if endpoint.presentation.surface == renderState.target.presentation.surface,
           endpoint.geometry.size == renderState.target.geometry.size {
            var next = renderState
            next.target = endpoint
            renderState = next
            return
        }

        // A structural reversal arriving during the short non-interactive
        // transition runs immediately after the current endpoint settles.
        pendingEndpoint = endpoint
    }

    private func begin(from source: Endpoint, to target: Endpoint) {
        completionTask?.cancel()
        generation &+= 1
        let transitionGeneration = generation
        resolveAnchorIfExpanding(from: source, to: target)
        renderState = RenderState(
            source: source,
            target: target,
            progress: 0,
            isTransitioning: true,
            generation: transitionGeneration
        )

        let duration = IslandMotion.surfaceDuration(toward: target.presentation.surface)
        completionTask = Task { [weak self] in
            // Wait one frame: the target panel mounts and completes its first layout first, then the animation starts, so the first few frames are not eaten by layout.
            try? await Task.sleep(nanoseconds: Self.mountFrameNanoseconds)
            guard !Task.isCancelled else { return }
            self?.animateToTarget(generation: transitionGeneration)

            // Allow one display frame for SwiftUI to commit the final
            // presentation value before removing the source endpoint.
            let nanoseconds = UInt64((duration + 0.02) * 1_000_000_000)
            try? await Task.sleep(nanoseconds: nanoseconds)
            guard !Task.isCancelled else { return }
            self?.finish(generation: transitionGeneration)
        }
    }

    private func animateToTarget(generation: UInt) {
        guard renderState.isTransitioning,
              renderState.generation == generation
        else { return }

        withAnimation(IslandMotion.surface(toward: renderState.target.presentation.surface)) {
            var next = renderState
            next.progress = 1
            renderState = next
        }
    }

    private func finish(generation: UInt) {
        guard renderState.isTransitioning,
              renderState.generation == generation
        else { return }

        let endpoint = renderState.target
        renderState = .stable(endpoint, generation: generation)
        completionTask = nil

        if let pendingEndpoint {
            self.pendingEndpoint = nil
            request(
                presentation: pendingEndpoint.presentation,
                size: pendingEndpoint.geometry.size,
                reduceMotion: false
            )
            // Opposite surface requests reuse the existing envelope instead of
            // shrinking and immediately growing the physical panel.
            if renderState.isTransitioning { return }
        }
    }

    private func completeImmediately(at endpoint: Endpoint) {
        resolveAnchorIfExpanding(from: renderState.target, to: endpoint)
        completionTask?.cancel()
        completionTask = nil
        pendingEndpoint = nil
        generation &+= 1
        renderState = .stable(endpoint, generation: generation)
    }

    /// Decide the anchor corner first, then enter the transition: the panel keeps the orb still on screen by this corner.
    private func resolveAnchorIfExpanding(from source: Endpoint, to target: Endpoint) {
        guard source.presentation.surface == .idle,
              target.presentation.surface == .peek,
              let anchorResolver
        else { return }
        anchor = anchorResolver()
    }
}
