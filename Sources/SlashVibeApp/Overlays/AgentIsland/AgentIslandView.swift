import SwiftUI

/// Agent Island panel, in the floating panel style of the design mock's device window (`V2DeviceWindow`):
/// pure black panel background, a `cardFill` title bar (logo + name + arrow), corner radius 12, thin stroke;
/// below the title bar is the session card list (cards are the same as the plugin management page cards). The collapsed state is an orb of the same diameter
/// as the circle of the voice input processing state, with the brand slash in the middle and the summary status at the upper right.
///
/// Open/close is the orb itself morphing (`IslandMorphSurface`): the orb sits at one upper corner of the panel (the anchor corner is decided by
/// whether the circle is on the left / right half of the screen), and the same shape grows from the circle into the panel and shrinks back when collapsing; the orb logo fades out first,
/// the panel content is laid out at its final size, clipped by the shape and fading in during the later phase, and the arrow rotates by the same progress.
/// The Peek size is computed directly from fixed chrome + viewport, with no hidden measurement tree. During open/close the NSPanel
/// is fixed at the envelope size, and only the shape, opacity and arrow angle are interpolated.
struct AgentIslandView: View {
    @ObservedObject var model: AgentIslandModel
    @ObservedObject var motion: AgentIslandMotionController
    var onDragEnded: (CGPoint) -> Void
    var onDragStateChange: (Bool) -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    /// Collapsed circle diameter: the circle the voice input processing-state capsule collapses into (`VoiceCapsule` is 48 high, width collapses to 48).
    static let collapsedDiameter: CGFloat = 48
    private var idleWidth: CGFloat { Self.collapsedDiameter }
    private var idleHeight: CGFloat { Self.collapsedDiameter }
    private let defaultPeekWidth: CGFloat = 340
    private let defaultPeekViewportHeight: CGFloat = 280
    /// Fixed chrome above and below the list: title bar + 13pt of padding above and below the list.
    private var peekChromeHeight: CGFloat { titleBarHeight + 26 }
    /// The title bar has the same height as the collapsed circle, so the logo coincides in both places.
    private var titleBarHeight: CGFloat { Self.collapsedDiameter }
    /// Padding above and below the list: chrome minus the title bar, split evenly.
    private var viewportInset: CGFloat { (peekChromeHeight - titleBarHeight) / 2 }

    private var peekWidth: CGFloat {
        model.customPeekSize?.width ?? defaultPeekWidth
    }

    private var peekViewportHeight: CGFloat {
        guard let size = model.customPeekSize else { return defaultPeekViewportHeight }
        return max(size.height - peekChromeHeight, 100)
    }

    var body: some View {
        surface(motion.renderState)
            .frame(
                maxWidth: .infinity,
                maxHeight: .infinity,
                alignment: motion.anchor == .leading ? .topLeading : .topTrailing
            )
            .onAppear(perform: synchronizeMotion)
            .onChange(of: model.presentationState) { _ in
                synchronizeMotion()
            }
            .onChange(of: model.customPeekSize) { _ in
                synchronizeMotion()
            }
            .onChange(of: reduceMotion) { _ in
                synchronizeMotion()
            }
            .onChange(of: model.isDragging) { _ in
                synchronizeMotion()
            }
            .onChange(of: model.isResizing) { _ in
                synchronizeMotion()
            }
    }

    // MARK: - Motion surface

    /// While a drag / resize gesture holds the panel, the surface is not switched: the drag handle is attached only to a stable surface, and once open/close starts
    /// the handle is removed, so an in-progress drag would not receive the release. Align after the gesture ends, when the
    /// presentationState read is already the latest.
    private func synchronizeMotion() {
        guard !model.isDragging, !model.isResizing else { return }
        let presentation = model.presentationState
        motion.request(
            presentation: presentation,
            size: naturalSize(for: presentation.surface),
            reduceMotion: reduceMotion
        )
    }

    private func naturalSize(for surface: AgentIslandSurface) -> CGSize {
        switch surface {
        case .idle:
            return CGSize(width: idleWidth, height: idleHeight)
        case .peek:
            return CGSize(
                width: peekWidth,
                height: peekViewportHeight + peekChromeHeight
            )
        }
    }

    /// The orb and the panel are the same morphing shape, attached to the canvas's upper corner by the anchor corner. During the transition the panel content is already mounted and
    /// not interactive; once stably expanded, the same view continues to be used (card state and scroll position are preserved).
    @ViewBuilder
    private func surface(_ state: AgentIslandMotionController.RenderState) -> some View {
        let targetSurface = state.target.presentation.surface
        let transitioning = state.isTransitioning
        let peekProgress: Double = {
            guard transitioning else { return targetSurface == .peek ? 1 : 0 }
            return Double(targetSurface == .peek ? state.progress : 1 - state.progress)
        }()
        let peekPresentation = targetSurface == .peek
            ? state.target.presentation
            : state.source.presentation
        let status = IslandCollapsedStatus.summarize(peekPresentation.uiState.cards)
        let showsPanel = transitioning || targetSurface == .peek
        let idleInteractive = !transitioning && targetSurface == .idle

        IslandMorphSurface(
            progress: peekProgress,
            diameter: Self.collapsedDiameter,
            panelSize: naturalSize(for: .peek),
            anchor: motion.anchor,
            emblem: IslandEmblem(status: status, diameter: Self.collapsedDiameter),
            panel: showsPanel
                ? peekPanel(
                    peekPresentation,
                    status: status,
                    interactive: !transitioning,
                    progress: peekProgress
                )
                .allowsHitTesting(!transitioning)
                : nil
        )
        .overlay {
            if idleInteractive {
                // In the collapsed state the whole circle is the drag handle, and a click expands.
                IslandPanelDragHandle(
                    onDragStateChange: onDragStateChange,
                    onDragEnded: onDragEnded,
                    onClick: { model.togglePeek() }
                )
                .clipShape(Circle())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(Text(verbatim: "SlashVibe"))
            }
        }
    }

    // MARK: - Title bar

    /// Title bar: the logo is on the anchor-corner side (same size and position as the collapsed orb), with the name beside it; the arrow on the other side.
    private func titleBar(status: IslandCollapsedStatus, chevronProgress: Double) -> some View {
        let emblem = IslandEmblem(status: status, diameter: Self.collapsedDiameter)
        let name = Text(verbatim: "SlashVibe")
            .font(Typography.caption(.medium))
            .foregroundStyle(Theme.Colors.inkSecondaryStrong)
            .lineLimit(1)
        // The same arrow as the sidebar account row and the avatar menu header: points down when collapsed, rotates to point up with progress when expanded.
        let chevron = SVIcon(asset: "V2ChevronDown", size: 14)
            .rotationEffect(.degrees(180 * chevronProgress))
            .foregroundStyle(Theme.Colors.textMuted)

        return HStack(spacing: 0) {
            switch motion.anchor {
            case .leading:
                emblem
                name
                Spacer(minLength: 0)
                chevron.padding(.trailing, Theme.Spacing.md)
            case .trailing:
                chevron.padding(.leading, Theme.Spacing.md)
                Spacer(minLength: 0)
                name
                emblem
            }
        }
        .allowsHitTesting(false)
    }

    // MARK: - Peek panel

    /// Panel content (excluding the backing plate and stroke; the backing plate is drawn by the morphing shape).
    private func peekPanel(
        _ presentation: AgentIslandPresentationState,
        status: IslandCollapsedStatus,
        interactive: Bool,
        progress: Double
    ) -> some View {
        VStack(spacing: 0) {
            titleBar(status: status, chevronProgress: progress)
                .frame(maxWidth: .infinity)
                .frame(height: titleBarHeight)
                .background(Theme.Colors.cardFill)
                .overlay {
                    if interactive {
                        IslandPanelDragHandle(
                            onDragStateChange: onDragStateChange,
                            onDragEnded: onDragEnded,
                            onClick: { model.closePeek() }
                        )
                    }
                }
            peekViewport(
                presentation,
                interactive: interactive
            )
            .padding(.horizontal, Theme.Spacing.md)
            .padding(.vertical, viewportInset)
        }
        .frame(
            width: peekWidth,
            height: peekViewportHeight + peekChromeHeight,
            alignment: .top
        )
        .overlay(alignment: .bottomTrailing) {
            if interactive {
                resizeGrip
            }
        }
    }

    // MARK: - Unified list (Peek)

    private func peekViewport(
        _ presentation: AgentIslandPresentationState,
        interactive: Bool
    ) -> some View {
        let cards = presentation.uiState.cards
        let count = cards.count

        return ZStack {
            if count == 0 {
                Text(AppCopy.islandNoSessions)
                    .font(Typography.caption())
                    .foregroundStyle(Theme.Colors.textMuted)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(alignment: .leading, spacing: Theme.Spacing.sm) {
                        // Identity = card ID: one card per session (parallel approvals are also merged into the same card,
                        // approve all is session-level, inside the card).
                        ForEach(cards, id: \.id) { card in
                            sessionCard(
                                card,
                                presentation: presentation,
                                interactive: interactive
                            )
                        }

                        if let error = presentation.uiState.actionError {
                            Text(error)
                                .font(Typography.caption())
                                .foregroundStyle(Theme.Colors.error)
                                .lineLimit(2)
                                .padding(.horizontal, Theme.Spacing.xs)
                        }
                    }
                }
            }
        }
        .frame(height: peekViewportHeight)
    }

    private func sessionCard(
        _ card: IslandCard,
        presentation: AgentIslandPresentationState,
        interactive: Bool
    ) -> some View {
        IslandSessionCard(
            card: card,
            isExpanded: presentation.expandedCardID == card.id,
            highlighted: interactive && model.highlightedCardID == card.id,
            animatesExpansion: interactive && !model.isResizing,
            onHoverChange: { hovering in
                guard interactive else { return }
                model.setHighlightedCard(hovering ? card.id : nil)
            },
            onToggleExpand: {
                guard interactive else { return }
                model.toggleExpandedCard(card.id)
            },
            onJump: {
                guard interactive else { return }
                model.openJump(card.jumpAnchor, sessionID: card.sessionID)
            },
            onApprove: {
                guard interactive else { return }
                model.approve($0)
            },
            onDeny: {
                guard interactive else { return }
                model.deny($0)
            },
            onApproveForSession: {
                guard interactive else { return }
                model.approveForSession($0)
            },
            onApproveAll: {
                guard interactive else { return }
                model.approveAll(sessionID: card.sessionID)
            },
            onSubmitQuestion: { request, answers in
                guard interactive else { return }
                model.submitQuestion(request: request, answers: answers)
            },
            onSkipQuestion: { request in
                guard interactive else { return }
                model.skipQuestion(request: request)
            },
            onSubmitPlanApproval: { request, responseOptionKey, feedback in
                guard interactive else { return }
                model.submitPlanApproval(request: request, responseOptionKey: responseOptionKey, feedback: feedback)
            },
            onSubmitUserActionDismissal: { request in
                guard interactive else { return }
                model.submitUserActionDismissal(request)
            }
        )
    }

    // MARK: - Resize grip

    private var resizeGrip: some View {
        IslandPanelResizeHandle(
            onResizeStateChange: { resizing in
                if resizing {
                    // Motion enters live mode first, then the model collapses the card; this structural update
                    // lands instantly and does not start the accordion animation.
                    motion.setResizing(true)
                    model.setResizing(true)
                } else {
                // On release: persist the final size once (during the drag only memory is changed; UserDefaults is not written)
                    model.commitCustomPeekSize()
                    model.setResizing(false)
                    motion.setResizing(false)
                    synchronizeMotion()
                }
            },
            onResize: { size in
                // During the drag: the panel frame follows the hand 1:1 (the grip calls setFrame itself), and content reflows instantly to the new size
                // (setCustomPeekSize only changes memory)
                model.setCustomPeekSize(size)
                motion.applyLiveSize(size)
            }
        )
        .frame(width: 24, height: 24)
        .padding(.trailing, 3)
        .padding(.bottom, 3)
        .help(AppCopy.islandResize)
    }
}
