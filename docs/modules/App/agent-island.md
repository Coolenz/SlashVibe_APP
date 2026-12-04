# Agent Island

Agent Island is one floating `NSPanel` with two surfaces, a collapsed orb and an expanded Peek panel. It reads `AgentMonitorCoordinator.makeSnapshotStream()`, projects them through `AgentIslandModel`, and shows question, approval and completion in that one panel, never in separate panel roots. The rules it shares with other overlays are in [Design system rules](design-system.md#floating-panels). It is a developer surface, switched on in Settings › Developer.

## Look

- The collapsed state is a 48pt orb, the diameter of the circle the voice-input processing capsule collapses into: an `islandSurface` fill, a `floatingSurface` hairline border, and the brand slash vector in the middle.
- A status badge rides the 45° upper-right circumference (`IslandCollapsedStatus`): a waiting-for-you count first, then a failure red dot, then a working blue dot, then nothing.
- The orb does not reuse the voice circle's green ring or outer glow. A resident panel glowing green reads as recording.
- The expanded panel follows the device window: night pure-black background (`Theme.Colors.islandSurface`), a `cardFill` title bar, a hairline border, `Theme.Radius.card` corners. Session cards match the plugin manager page cards.
- Buttons, icon buttons, menu rows, status dots and font sizes reuse the main-window components (`SVButton`, `SVIconButton`, `SVMenuRow`, `Typography`). Nothing is custom-drawn.
- The panel follows the app's light/dark setting: `SwiftUIFloatingPanelHost(appearance: .followsApp)`.

## Open and close

- Orb ↔ Peek is the orb itself morphing (`IslandMorphSurface`). One shape, anchored at its anchor corner, grows width and height together from 48 to the panel size while the corner radius goes 24 → `Theme.Radius.card`, never beyond half the short side. Collapse shrinks back the same way.
- During the morph:
  - the orb identity fades out within the first 35% of progress, outside the clip;
  - the panel content lays out once at the final size, is cropped by the shape, and fades in after 40% — it is never stretched along with the shape;
  - the header arrow rotates with the same progress.
- No springs, no whole-panel scaling, no slide-in.
- The expansion direction is decided once per expansion, from the orb center at the anchor corner (`AgentIslandMotionController.anchorResolver`), and collapse reuses it:
  - orb center in the left half or the middle of the visible screen area, including the default top-center with a 1pt tolerance → top-left corner, expanding toward the bottom right;
  - right half → top-right corner, expanding toward the bottom left.
- The title bar places the identity, in the orb's spot, and the name on the anchor-corner side, and the arrow on the other side.
- Card details open with `OverlayMotion.disclosureReveal`; the arrow rotates in the same transaction.
- Durations: open 0.24s, close 0.18s, card 0.28s. Curves match the main window: ease-out to open, ease-in to close. Under Reduce Motion everything jumps straight to its endpoint.
- Motion uses SwiftUI's native one-shot interpolation: no `TimelineView` or display-link clock frame-by-frame sampling, and no per-frame publishes of an ObservableObject. After the target panel mounts, wait one frame before the animation starts.
- Do not reintroduce a hidden target-measurement surface, a resident copy of the full source and target card trees, `scaleEffect` text scaling, a global accordion clock, or per-frame `NSPanel` resizes.
- During a surface transition only one Peek tree and one lightweight orb identity are mounted. The Peek tree keeps the same view identity before and after the reveal; it is not rebuilt when expansion ends.

## Sizing

- Sizes are computed directly. Idle is 48×48. Peek is `customPeekSize`, default 340×354: 74pt of chrome (a 48pt title bar plus 13pt list padding top and bottom) over a 280pt viewport. No `GeometryReader` measurement for these two endpoints.
- Before opening, the `NSPanel` expands once to an envelope that contains the source and the target. The frame stays fixed during visible motion and tightens back to idle once, after the close completes. Expansion and collapse keep the anchor corner fixed, clamped when necessary.
- The panel is positioned at the default anchor only on first display. A defaults change while it is visible does not re-center it.
- `AgentIslandMotionController.RenderState.canvasSize` is the panel size a state needs: the envelope during a transition, the target surface at rest. `AgentIslandOverlayController.layoutPanel(for:)` is the only writer of the AppKit frame, derived from that state.
- **One frame writer.** Nothing else writes the panel frame. The entrance is a fade only (`FloatingPanelAnimator.present`), and the hosting view sits inside a container so that a root `NSHostingView` cannot resize the window. After a frame change, a gesture end, or a screen-parameter change, the controller re-derives the frame; a size mismatch at rest is logged at error level and corrected.
- **Never resize the panel inside a `@Published` `willSet`.** `$renderState` emits before the value is stored, so its re-layout is deferred to the next run-loop pass and reads the current state. A window resize nested in SwiftUI's change notification drops the update right after it: after a close the orb handle is never mounted again, and the orb stays as its last frame, ignoring clicks and drags.
- **A gesture owns the panel.** While `isDragging` or `isResizing` is true, no surface transition starts: `AgentIslandView.synchronizeMotion` returns early and re-syncs when the gesture ends, so the handle that received mouseDown stays mounted until mouseUp. A handle that leaves the view tree ends its own gesture.

## Card content and order

- A card that has a prompt carries a `you:` row with it, collapsed and expanded alike (`IslandCompactSummary.userRow`). The prompt is `taskPrompt` passed through the display rule of its agent (`AgentUserPromptDisplay`): Codex drops everything before a request marker confirmed from real captures (`## My request:` or `## My request for Codex:`) and shows what follows; the other agents show the raw text. A new agent joins that switch with the raw text and gets a stripping rule only after a capture confirms its wrapper. Stripping happens at render time; Domain and the registry keep the raw text.
- A session card has one agent row below it (`IslandCompactSummary.sessionAgentRow`): the reply when completed, the error when failed, and the latest progress narration while working.
- In the collapsed state of a working card that has a task list, a step line sits below the summary: the completed count, the total, and the current item, which is the first item in progress or else the first pending one (`IslandSessionCard.todoListSummaryLine`).
- The list is ordered by the time of the user's most recent prompt, newest first, whatever the state of the card: the start time of the main turn, else the last activity time (`AgentIslandModel.userPromptRecency`). The agent's own activity does not raise a card. Ties are broken by the last activity time and then by session id, so two cards with the same key keep their places between snapshots.

## Card expansion

- Collapsed and expanded are the same body tree. The agent message is the same `Text`, and the full-text layout is mounted only while hovered or expanded.
  - Hover pre-warms the layout: it is ready before the click, so expansion only moves the container height and the `Text` does not re-layout.
  - Collapse crops the viewport to one line using the exact line height, measured from a single line of the same font — the height of a `lineLimit(1)` line, with no second-line glyph leak. Switching between the two representations does not shift.
  - Scrolling is disabled and scrollbars are hidden when collapsed. The expanded viewport is capped at 120pt with internal scrolling.
  - When not hovered, or during a resize, it falls back to the `lineLimit(1)` single-line lightweight representation. A collapsed card does not keep the full-text layout resident, so each resize-width event re-lays out one line only.
  - The expanded state's scrollbar is always visible via `.scrollIndicators(.visible)`, so it appears reliably once the reply overflows, with no delayed-timer state. It is hidden when collapsed.
- Chips and todo (collapsed only) and the activity area (expanded only) each fade out in place and open from the top edge with `disclosureReveal`. Do not introduce a second detail tree for a cross-fade.
- `IslandMeasuredAccordion` measures the body's natural height and tweens the height explicitly with a local SwiftUI animation when it changes.
  - Content is top-aligned and clipped, so expanding reveals the full text downward from the first line of the message.
  - It does not connect to `AgentIslandMotionController` and does not change the Peek viewport or the `NSPanel` canvas.
  - When the detail content's own height changes, it continues from the currently displayed height.
- At most one card is expanded at a time.
- When a resize starts, collapse the expanded card (`setResizing(true)` → `expandedCardID = nil`) and set `bodyAnimation` to nil, so that a long text's layout animation does not stack on every resize event.

## Resize

- Dragging: the panel frame follows each event 1:1 with `setFrame` (the grip holds the window reference itself), and the content re-lays out immediately at the new size. `model.setCustomPeekSize` only changes memory, clamped to the minimum and the screen bounds; on release `commitCustomPeekSize` persists once. `layoutPanel` does not write while `isResizing` is true.
- The currently expanded card collapses as soon as the resize starts, so a long reply does not take part in live text re-layout during the drag.

## Interaction

- Handles (orb handle, title-bar handle, resize grip) live inside their own endpoint surfaces.
- Expand and collapse hit areas: the whole card including padding and inter-row whitespace, the card header (at least 32pt tall), and each section's full row are all tappable. In-card buttons, text fields, and selectable text sit above them and take the tap.
- During the brief window of a surface transition neither source nor target is interactive. Once settled, only the target surface is enabled, so rapid toggling, dragging, and the motion choreography do not contend for the panel frame.
- A presentation change that arrives during a drag — the first snapshot auto-opening the panel while the user is moving the orb — takes effect when the drag ends.

## Hover

- Card hover highlight: 0.12s easeOut, disabled under `reduceMotion`.

## Related

- Related: [[modules/App/design-system]]
- Related: [[modules/AgentMonitoring/overview]]
- Implemented by: `Sources/SlashVibeApp/Overlays/AgentIsland/AgentIslandOverlayController.swift`
- Implemented by: `Sources/SlashVibeApp/Overlays/AgentIsland/AgentIslandMotionController.swift`
