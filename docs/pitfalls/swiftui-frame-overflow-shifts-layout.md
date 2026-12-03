# Content wider than a fixed SwiftUI frame overflows symmetrically and shifts alignment

## Symptom

- Opening the avatar menu shifts its header (avatar, name, chevron) roughly 6 pt left relative to the sidebar account row, causing a visible jump.
- Reproduces only in some UI languages: Chinese aligns cleanly while English shifts, identically on every page.

## Root cause

`.frame(width: W)` proposes width `W` to its child. When uncompressible `fixedSize` content inside the child (menu labels, segmented controls) exceeds `W`, the child keeps its wider size and **overflows according to the frame's alignment (centered by default)** while the frame itself does not move. In the account menu, the English "Appearance" plus Dark / Light row exceeds the fixed width by about 12 pt, overflowing 6 pt on each side and pushing the header 6 pt left.

The same mechanism applies to `.frame(maxWidth: .infinity)`: `maxWidth` sets only an upper bound, so when a child's minimum width exceeds the proposed width, the frame adopts the child's width and the parent centers it, pushing page content past both edges at narrow window widths.

## Clues

- The alignment offset equals half of a row's overflow → centered overflow; inspect which child cannot compress further.
- Reproduces only in a specific language or narrow window width → copy length or available width hit a minimum-width floor rather than a coordinate calculation error.
- Offscreen verification: composite the overlay semi-transparently over the trigger row via `NSHostingView` and `cacheDisplay`; the ghost offset measures the exact misalignment.

## Rules

- **Leave the overall container width unfixed for pixel-aligned overlays.** Fix only the aligned portion's width (such as the header) and give the container `fixedSize(horizontal: true, vertical: false)` so longer content grows away from the aligned edge (see `AccountMenuPopover`).
- **Verify UI layouts in the longest supported language (English) and at the minimum window width (`Theme.Layout.minWindowWidth`).**

## Related

- Related: [[modules/App/design-system]]
- Implemented by: `Sources/SlashVibeApp/Features/Shell/AccountMenuPopover.swift`
- Tests: `Tests/SlashVibeTests/AppShell/AccountMenuAlignmentTests.swift`
