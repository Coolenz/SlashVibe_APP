# Design system rules

Feature views use the design system as it is: semantic tokens and one component for each kind of control. A view adds no private chrome, no parallel token stack, and no default focus ring.

## Tokens

- The only source of visual tokens is `Theme` and `Typography` in `DesignSystem/`.
- **Type, radius, spacing** use semantic roles only. Font size is `Typography.display / pageTitle / chapterTitle / emptyTitle / sectionTitle / body / control / caption / micro / badgeDigit / mono / symbol(_:)`. Corner radius is `Theme.Radius.card / control / small / dialog` (plus `badge` for floating layers), with `Capsule()` for tags. Spacing is `Theme.Spacing.xxs…page`, a 4/8-based scale: a value off the scale rounds down inside a control and up between blocks. `Scripts/checks/check_design_tokens.sh` rejects hard-coded font sizes in `Features`.
- Overlays use `Typography.Compact`; onboarding uses `Typography.onboarding(size:)`.
- **Accent.** `Theme.Colors.accent` (`#72FF47` dark / `#111111` light) and `logoAccent` (`#72FF47` dark / `#3CC700` light) are the brand accent roles. An accent button is outlined green text in dark mode and a solid `accentFill` (`#72FF47`) with dark text in light mode (`SVButton` variants). No large pure neon-green fill sits behind a primary action.
- **Text roles** on form surfaces (Settings sheets, the status-bar popover):

| Role | Token | Use for |
|---|---|---|
| Primary | `textPrimary` (`inkPrimary`) | page titles, row values, toggle titles, primary buttons |
| Secondary | `textSecondary` (`ink2`) | field labels, change links, secondary buttons, inactive sidebar items |
| Muted | `textMuted` (`inkMuted` / `ink3`) | section labels, hints, placeholders, empty states, subtitles |

`ink4` is not readable on dark surfaces: decoration only.

## Controls

Each kind of control has exactly one implementation under `DesignSystem/Components/`.

| Intent | Component |
|---|---|
| Text or icon button on pages and in settings rows | `SVPageButton` → `SVButton` |
| Button inside a dialog, page header, or auth form | `SVOverlayButton` → `SVButton` |
| Inline text link | `SVLink` |
| Icon-only button (close, paging, delete, play) | `SVIconButton`; close is `SVIconButton.close`, with a 40pt hit area |
| Dialog and confirmation | `SVDialog` (optional fixed height, scrolling content), `SVConfirmDialog` |
| Toggle | `SVSwitch` |
| Dropdown | `SVSelect`. The one exception is the keymap page's `KeymapMenuPanel`, which carries position notes and keyboard navigation |
| Text input | `FormField`, in place of `.textFieldStyle(.roundedBorder)` outside the design system |

- **Focus rings.** Custom desktop controls do not show the default blue keyboard focus ring. Design System buttons and picker rows use `.buttonStyle(.plain)` with `.focusable(false)`; a new interactive component follows the same pattern.
- **Surfaces.** Cards and blocks are soft fill only, with no stroke: `AppSurface` and `.appBordered(...)` default to `showsBorder: false` (`cardFill`, no edge). Input and popover chrome — text fields, pickers, footer popovers — pass `showsBorder: true` for a `ruleSoft` hairline. No ad-hoc stroke overlay on a card; the selection affordance is an `accentSoft` fill tint.
- **Alignment.** A block that must align pixel-for-pixel with another gets no fixed width for the whole. Fix the aligned part's width and give the block `fixedSize(horizontal:)`, so longer content grows away from the aligned edge (`AccountMenuPopover`). Acceptance covers the longest UI language (English) and the minimum window width, `Theme.Layout.minWindowWidth`. The failure this avoids is in [Content wider than its frame](../../pitfalls/swiftui-frame-overflow-shifts-layout.md).

## Appearance

The app is dark by default and locks its appearance at the root of each surface.

- **SwiftUI surfaces** (main window, StatusBar, sheets) call `.appLockedAppearance()` once at the root, in place of a bare `preferredColorScheme(.dark)`.
- **A floating `NSPanel`** takes the lock only from `SwiftUIFloatingPanelHost` (default `darkAqua`). Agent Island passes `appearance: .followsApp` and is re-synced by `AppAppearance.apply`. A new overlay goes through that host; no appearance modifier on leaf overlay views.

## Floating panels

- Build a borderless overlay panel on `SwiftUIFloatingPanelHost`. SwiftUI owns the content size: `.frame` or intrinsic layout, with `NSHostingController.sizingOptions = [.preferredContentSize]` in `.intrinsic` mode (`[.intrinsicContentSize]` in `.manual` mode).
- Controllers decide visibility only, and call `prepareForDisplay()` before `orderFront`. Panel geometry follows `preferredContentSize` updates (`didSet` in `FloatingPanelHostingController`) while visible.
- Do not call `panel.setContentSize` from a Combine sink: it races SwiftUI layout and triggers AppKit `layoutSubtreeIfNeeded` recursion warnings.
- Clip the shape before the shadow (`floatingPanelSurface(...)`) to avoid rectangular shadow artifacts.
- The home window keeps `isMovableByWindowBackground = false`, set by `HomeWindowConfigurator`, so content and button areas do not drag the window.
- A panel that can move or resize uses `FloatingPanelPlacementState`: once the user drags it, size changes clamp to the visible screen instead of snapping back to the default anchor.
- Agent Island follows its own contract in [Agent Island](agent-island.md).

## Related

- Related: [[modules/App/overview]]
- Related: [[modules/App/agent-island]]
- Implemented by: `Sources/SlashVibeApp/DesignSystem/Theme.swift`
- Implemented by: `Sources/SlashVibeApp/DesignSystem/Typography.swift`
